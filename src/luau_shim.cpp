/* luau_shim.cpp — 把 Luau 的 C++ API 包成宿主能用的 C 接口。
 *
 * 宿主（Zig）看不到 lua_State：插件与宿主都只通过 zilu_api_v1 的函数指针表接触世界。 */

#include "luau_shim.h"

#include "lua.h"
#include "lualib.h"
#include "luacode.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ZILU_STATE_REGISTRY_KEY "zilu.state"
#define ZILU_MODULES_REGISTRY_KEY "zilu.modules"

struct zilu_plugin_entry {
    const zilu_module* module;
    struct zilu_plugin_entry* next;
};

struct zilu_state {
    lua_State* L;
    int sandboxed;

    /* ret_error 把消息存起来，等插件栈帧退出后再向 Luau 抛错：
     * 异常不应该穿过插件自己的栈帧（插件可能是 Zig 写的，没有异常支持）。 */
    char* pending_error;

    /* 插件函数指针的宿主侧副本：作为 lightuserdata 上值传给 Lua 闭包。 */
    zilu_luafn* fn_slots;
    size_t fn_slot_count;
    size_t fn_slot_capacity;

    struct zilu_plugin_entry* plugins;
};

static zilu_state* state_of(lua_State* L)
{
    lua_getfield(L, LUA_REGISTRYINDEX, ZILU_STATE_REGISTRY_KEY);
    zilu_state* s = (zilu_state*)lua_tolightuserdata(L, -1);
    lua_pop(L, 1);
    return s;
}

/* ---------- zilu_api_v1 的实现 ---------- */

static void* api_alloc(size_t size)
{
    return malloc(size);
}

static void api_dealloc(void* ptr, size_t size)
{
    (void)size;
    free(ptr);
}

static int api_arg_count(zilu_state* s)
{
    return lua_gettop(s->L);
}

static int api_arg_is_string(zilu_state* s, int idx)
{
    return lua_type(s->L, idx) == LUA_TSTRING;
}

static const char* api_arg_string(zilu_state* s, int idx, size_t* len)
{
    return lua_tolstring(s->L, idx, len);
}

static double api_arg_number(zilu_state* s, int idx)
{
    return lua_tonumber(s->L, idx);
}

static int api_arg_bool(zilu_state* s, int idx)
{
    return lua_toboolean(s->L, idx);
}

static void api_ret_nil(zilu_state* s)
{
    lua_pushnil(s->L);
}

static void api_ret_bool(zilu_state* s, int value)
{
    lua_pushboolean(s->L, value);
}

static void api_ret_number(zilu_state* s, double value)
{
    lua_pushnumber(s->L, value);
}

static void api_ret_string(zilu_state* s, const char* bytes, size_t len)
{
    lua_pushlstring(s->L, bytes, len);
}

static void api_ret_error(zilu_state* s, const char* message)
{
    free(s->pending_error);
    s->pending_error = strdup(message ? message : "error");
}

static const zilu_api_v1 g_api = {
    ZILU_ABI_VERSION,
    api_alloc,
    api_dealloc,
    api_arg_count,
    api_arg_is_string,
    api_arg_string,
    api_arg_number,
    api_arg_bool,
    api_ret_nil,
    api_ret_bool,
    api_ret_number,
    api_ret_string,
    api_ret_error,
};

/* ---------- 插件函数的 trampoline ---------- */

static int module_trampoline(lua_State* L)
{
    zilu_state* s = state_of(L);
    zilu_luafn* slot = (zilu_luafn*)lua_tolightuserdata(L, lua_upvalueindex(1));

    if (!s || !slot || !*slot)
    {
        luaL_errorL(L, "zilu: plugin function is not callable");
        return 0;
    }

    int base = lua_gettop(L);

    free(s->pending_error);
    s->pending_error = NULL;

    (*slot)(s, NULL);

    if (s->pending_error)
    {
        char* msg = s->pending_error;
        s->pending_error = NULL;
        luaL_errorL(L, "%s", msg);
    }

    /* 插件必须恰好给出一个返回值；没给就当 nil，给多了就只留最后一个。 */
    if (lua_gettop(L) == base)
        lua_pushnil(L);
    else
        lua_settop(L, base + 1);

    return 1;
}

/* ---------- require ---------- */

static int zilu_require(lua_State* L)
{
    zilu_state* s = state_of(L);
    const char* name = luaL_checkstring(L, 1);

    if (strncmp(name, "zilu.", 5) == 0)
    {
        if (s->sandboxed)
        {
            luaL_errorL(
                L,
                "zilu: module '%s' needs system capabilities; run with --non-sandbox to unlock it",
                name);
            return 0;
        }

        lua_getfield(L, LUA_REGISTRYINDEX, ZILU_MODULES_REGISTRY_KEY);
        lua_getfield(L, -1, name);
        lua_remove(L, -2);

        if (lua_isnil(L, -1))
        {
            lua_pop(L, 1);
            luaL_errorL(L, "zilu: module '%s' is not installed", name);
            return 0;
        }

        return 1;
    }

    luaL_errorL(L, "zilu: module '%s' not found", name);
    return 0;
}

/* ---------- 生命周期 ---------- */

static void open_lib(lua_State* L, lua_CFunction fn, const char* name)
{
    lua_pushcfunction(L, fn, NULL);
    lua_pushstring(L, name);
    lua_call(L, 1, 0);
}

zilu_state* zilu_state_open(int sandboxed)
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

    lua_pushlightuserdata(s->L, s);
    lua_setfield(s->L, LUA_REGISTRYINDEX, ZILU_STATE_REGISTRY_KEY);

    /* 模块表：require 从这里取插件模块 */
    lua_newtable(s->L);
    lua_setfield(s->L, LUA_REGISTRYINDEX, ZILU_MODULES_REGISTRY_KEY);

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

    lua_pushcfunction(s->L, zilu_require, "require");
    lua_setglobal(s->L, "require");

    return s;
}

void zilu_state_close(zilu_state* s)
{
    if (!s)
        return;

    struct zilu_plugin_entry* e = s->plugins;
    while (e)
    {
        struct zilu_plugin_entry* next = e->next;
        free(e);
        e = next;
    }

    free(s->fn_slots);
    free(s->pending_error);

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
        const char* msg = lua_tostring(s->L, -1);
        snprintf(err, errcap, "%s", msg ? msg : "luau: load failed");
        lua_pop(s->L, 1);
        return -1;
    }

    status = lua_pcall(s->L, 0, 0, 0);
    if (status != 0)
    {
        const char* msg = lua_tostring(s->L, -1);
        snprintf(err, errcap, "%s", msg ? msg : "luau: runtime error");
        lua_pop(s->L, 1);
        return -1;
    }

    return 0;
}

/* 给插件函数指针在宿主侧开一个稳定的槽位。 */
static int push_fn_slot(zilu_state* s, zilu_luafn fn)
{
    if (s->fn_slot_count == s->fn_slot_capacity)
    {
        size_t capacity = s->fn_slot_capacity ? s->fn_slot_capacity * 2 : 16;
        zilu_luafn* slots = (zilu_luafn*)realloc(s->fn_slots, capacity * sizeof(zilu_luafn));
        if (!slots)
            return -1;
        s->fn_slots = slots;
        s->fn_slot_capacity = capacity;
    }

    s->fn_slots[s->fn_slot_count] = fn;
    lua_pushlightuserdata(s->L, &s->fn_slots[s->fn_slot_count]);
    s->fn_slot_count++;
    return 0;
}

int zilu_plugin_register(zilu_state* s, zilu_plugin_init_fn init_fn, char* err, size_t errcap)
{
    if (!init_fn)
    {
        snprintf(err, errcap, "zilu: plugin has no %s symbol", ZILU_PLUGIN_INIT_SYMBOL);
        return -1;
    }

    const zilu_module* module = NULL;
    int status = init_fn(&g_api, &module);

    if (status != 0 || !module || !module->name)
    {
        snprintf(err, errcap, "zilu: plugin init failed");
        return -1;
    }

    /* 模块函数表 */
    lua_newtable(s->L);

    for (const zilu_func* f = module->funcs; f && f->name; f++)
    {
        if (push_fn_slot(s, f->func) != 0)
        {
            lua_pop(s->L, 2);
            snprintf(err, errcap, "zilu: out of memory");
            return -1;
        }

        lua_pushcclosurek(s->L, module_trampoline, f->name, 1, NULL);
        lua_setfield(s->L, -2, f->name);
    }

    /* 注册进模块表：zilu.modules[name] = 模块函数表 */
    lua_getfield(s->L, LUA_REGISTRYINDEX, ZILU_MODULES_REGISTRY_KEY);
    lua_pushvalue(s->L, -2);
    lua_setfield(s->L, -2, module->name);
    lua_pop(s->L, 2);

    struct zilu_plugin_entry* entry = (struct zilu_plugin_entry*)calloc(1, sizeof(struct zilu_plugin_entry));
    if (!entry)
    {
        snprintf(err, errcap, "zilu: out of memory");
        return -1;
    }

    entry->module = module;
    entry->next = s->plugins;
    s->plugins = entry;

    return 0;
}
