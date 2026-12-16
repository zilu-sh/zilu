/* luau_shim.cpp —— 把 Luau 的 C++ API 包成宿主能用的 C 接口。
 *
 * 宿主侧只做两件事：开一个状态、把 zilu 库放进去。
 * 插件机制已经没有了 —— zilu 现在是一个能被普通 Lua 与 Luau 直接用的库。 */

#include "luau_shim.h"

#include "lua.h"
#include "lualib.h"
#include "luacode.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ZILU_MODULE_REGISTRY_KEY "zilu.module"

struct zilu_state {
    lua_State* L;
    int sandboxed;
};

static void open_lib(lua_State* L, lua_CFunction fn, const char* name)
{
    lua_pushcfunction(L, fn, NULL);
    lua_pushstring(L, name);
    lua_call(L, 1, 0);
}

/* require("zilu") / require("zilu.fs") —— 从注册表里那张模块表取。 */
static int zilu_require(lua_State* L)
{
    const char* name = luaL_checkstring(L, 1);

    lua_getfield(L, LUA_REGISTRYINDEX, ZILU_MODULE_REGISTRY_KEY);
    if (lua_isnil(L, -1))
    {
        lua_pop(L, 1);
        luaL_errorL(L, "zilu: no host module is loaded");
        return 0;
    }

    if (strcmp(name, "zilu") == 0)
        return 1;

    if (strncmp(name, "zilu.", 5) == 0)
    {
        lua_getfield(L, -1, name + 5);
        lua_remove(L, -2);
        if (lua_isnil(L, -1))
        {
            lua_pop(L, 1);
            luaL_errorL(L, "zilu: module '%s' does not exist", name);
            return 0;
        }
        return 1;
    }

    lua_pop(L, 1);
    luaL_errorL(L, "zilu: module '%s' not found", name);
    return 0;
}

zilu_state* zilu_state_open(int sandboxed, const zilu_module_entry* modules, size_t module_count)
{
    zilu_state* s = (zilu_state*)calloc(1, sizeof(zilu_state));
    if (!s)
        return NULL;

    s->L = luaL_newstate();
    if (!s->L)
    {
        free(s);
        return NULL;
    }

    s->sandboxed = sandboxed;

    open_lib(s->L, luaopen_base, "");
    open_lib(s->L, luaopen_coroutine, LUA_COLIBNAME);
    open_lib(s->L, luaopen_table, LUA_TABLIBNAME);
    open_lib(s->L, luaopen_string, LUA_STRLIBNAME);
    open_lib(s->L, luaopen_math, LUA_MATHLIBNAME);
    open_lib(s->L, luaopen_utf8, LUA_UTF8LIBNAME);
    open_lib(s->L, luaopen_bit32, LUA_BITLIBNAME);
    open_lib(s->L, luaopen_buffer, LUA_BUFFERLIBNAME);
    open_lib(s->L, luaopen_vector, LUA_VECLIBNAME);

    /* os 会泄漏宿主时间，debug 能摸到内部结构 —— 沙箱里都不开。 */
    if (!sandboxed)
    {
        open_lib(s->L, luaopen_os, LUA_OSLIBNAME);
        open_lib(s->L, luaopen_debug, LUA_DBLIBNAME);
    }

    /* zilu 的模块：非沙箱才加载，聚成一张表。 */
    lua_pushnil(s->L);
    lua_setfield(s->L, LUA_REGISTRYINDEX, ZILU_MODULE_REGISTRY_KEY);

    if (modules && !sandboxed && module_count > 0)
    {
        lua_newtable(s->L); // 聚合表

        for (size_t i = 0; i < module_count; i++)
        {
            if (modules[i].init(s->L) == 0)
            {
                lua_pop(s->L, 1);
                continue;
            }
            lua_setfield(s->L, -2, modules[i].name);
        }

        lua_setfield(s->L, LUA_REGISTRYINDEX, ZILU_MODULE_REGISTRY_KEY);
    }

    lua_pushcfunction(s->L, zilu_require, "require");
    lua_setglobal(s->L, "require");

    return s;
}

void zilu_state_close(zilu_state* s)
{
    if (!s)
        return;

    if (s->L)
        lua_close(s->L);

    free(s);
}

int zilu_state_run(zilu_state* s, const char* source, size_t len, const char* chunkname, char* err, size_t errcap)
{
    lua_CompileOptions opts;
    memset(&opts, 0, sizeof(opts));
    opts.optimizationLevel = 1;
    opts.debugLevel = 1;

    size_t bytecode_size = 0;
    char* bytecode = luau_compile(source, len, &opts, &bytecode_size);
    if (!bytecode)
    {
        snprintf(err, errcap, "luau: compile failed");
        return -1;
    }

    int status = luau_load(s->L, chunkname, bytecode, bytecode_size, 0);
    free(bytecode);

    if (status != 0)
    {
        size_t len = 0;
        const char* msg = lua_tolstring(s->L, -1, &len);
        if (!msg)
        {
            snprintf(err, errcap, "luau: load failed");
        }
        else
        {
            if (len >= errcap)
                len = errcap - 1;
            memcpy(err, msg, len);
            err[len] = '\0';
        }
        lua_pop(s->L, 1);
        return -1;
    }

    status = lua_pcall(s->L, 0, 0, 0);
    if (status != 0)
    {
        size_t len = 0;
        const char* msg = lua_tolstring(s->L, -1, &len);
        if (!msg)
        {
            snprintf(err, errcap, "luau: runtime error");
        }
        else
        {
            if (len >= errcap)
                len = errcap - 1;
            memcpy(err, msg, len);
            err[len] = '\0';
        }
        lua_pop(s->L, 1);
        return -1;
    }

    return 0;
}
