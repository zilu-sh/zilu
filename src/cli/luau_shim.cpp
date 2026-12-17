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

/* ---------- rockspec ---------- */

/* rockspec 就是一段 Lua 代码 —— 求值它，把关心的字段取出来。
 *
 * 为什么在这儿做（而不是在 Zig 侧写个解析器）：
 * rockspec 里可以写任意 Lua 表达式（版本拼接、条件分支……），
 * 只有真的跑一遍 Lua 才知道结果。我们内嵌了 Luau，不多要任何依赖。
 *
 * 输出的行格式："键\t值"。 */

typedef struct
{
    char* buf;
    size_t cap;
    size_t len;
} out_buf;

static void out_add(out_buf* o, const char* key, const char* value)
{
    if (!value)
        return;

    size_t klen = strlen(key);
    size_t vlen = strlen(value);

    if (o->len + klen + vlen + 2 >= o->cap)
        return;

    memcpy(o->buf + o->len, key, klen);
    o->len += klen;
    o->buf[o->len++] = '\t';
    memcpy(o->buf + o->len, value, vlen);
    o->len += vlen;
    o->buf[o->len++] = '\n';
    o->buf[o->len] = '\0';
}

/* 取表里的字符串字段；不是字符串就当没有。
 *
 * 返回的是一份拷贝 —— 栈上的东西弹掉就没了。 */
static char* field_string(lua_State* L, int table_index, const char* key)
{
    lua_getfield(L, table_index, key);

    char* copy = NULL;
    if (lua_type(L, -1) == LUA_TSTRING)
    {
        const char* v = lua_tostring(L, -1);
        copy = strdup(v ? v : "");
    }
    else if (lua_type(L, -1) == LUA_TNUMBER)
    {
        const char* v = lua_tostring(L, -1);   /* 数字转字符串 */
        copy = strdup(v ? v : "");
    }

    lua_pop(L, 1);
    return copy;
}

/* 遍历一张表，把每个 "键=值" 取出来。 */
static void emit_table(lua_State* L, int table_index, const char* prefix, out_buf* o)
{
    /* 表的下标要**先固定下来** —— 下面压了 nil，相对下标就变了。 */
    int abs = lua_absindex(L, table_index);

    lua_pushnil(L);
    while (lua_next(L, abs) != 0)
    {
        /* 栈：key, value */
        if (lua_isstring(L, -1) && lua_isstring(L, -2))
        {
            const char* key = lua_tostring(L, -2);
            const char* value = lua_tostring(L, -1);

            char name[512];
            snprintf(name, sizeof(name), "%s%s", prefix, key);
            out_add(o, name, value);
        }
        lua_pop(L, 1);
    }
}

int zilu_state_eval_rockspec(zilu_state* s, const char* source, size_t len, char* out, size_t outcap, char* err, size_t errcap)
{
    out[0] = '\0';

    lua_State* L = s->L;

    lua_CompileOptions opts;
    memset(&opts, 0, sizeof(opts));
    opts.optimizationLevel = 1;
    opts.debugLevel = 0;

    size_t bytecode_size = 0;
    char* bytecode = luau_compile(source, len, &opts, &bytecode_size);
    if (!bytecode)
    {
        snprintf(err, errcap, "rockspec: 编译不过");
        return -1;
    }

    int status = luau_load(L, "=rockspec", bytecode, bytecode_size, 0);
    free(bytecode);

    if (status != 0)
    {
        size_t elen = 0;
        const char* msg = lua_tolstring(L, -1, &elen);
        if (msg)
        {
            if (elen >= errcap)
                elen = errcap - 1;
            memcpy(err, msg, elen);
            err[elen] = '\0';
        }
        lua_pop(L, 1);
        return -1;
    }

    status = lua_pcall(L, 0, 1, 0);
    if (status != 0)
    {
        size_t elen = 0;
        const char* msg = lua_tolstring(L, -1, &elen);
        if (msg)
        {
            if (elen >= errcap)
                elen = errcap - 1;
            memcpy(err, msg, elen);
            err[elen] = '\0';
        }
        lua_pop(L, 1);
        return -1;
    }

    /* rockspec 通常是**给全局赋值**（package = "..." 那种），不返回表。
     * 返回表的就用返回值；没返回表的读全局。 */
    if (!lua_istable(L, -1))
    {
        lua_pop(L, 1);
        lua_pushvalue(L, LUA_GLOBALSINDEX);
    }

    out_buf o = { out, outcap, 0 };

    char* package_name = field_string(L, -1, "package");
    if (package_name)
    {
        out_add(&o, "package", package_name);
        free(package_name);
    }

    char* version = field_string(L, -1, "version");
    if (version)
    {
        out_add(&o, "version", version);
        free(version);
    }

    /* source.url */
    lua_getfield(L, -1, "source");
    if (lua_istable(L, -1))
    {
        char* url = field_string(L, -1, "url");
        if (url)
        {
            out_add(&o, "source.url", url);
            free(url);
        }
    }
    lua_pop(L, 1);

    /* build.type / build.modules / build.install.lib */
    lua_getfield(L, -1, "build");
    if (lua_istable(L, -1))
    {
        char* type = field_string(L, -1, "type");
        if (type)
        {
            out_add(&o, "build.type", type);
            free(type);
        }

        lua_getfield(L, -1, "modules");
        if (lua_istable(L, -1))
            emit_table(L, -1, "build.modules.", &o);
        lua_pop(L, 1);

        lua_getfield(L, -1, "install");
        if (lua_istable(L, -1))
        {
            lua_getfield(L, -1, "lib");
            if (lua_istable(L, -1))
                emit_table(L, -1, "build.install.lib.", &o);
            lua_pop(L, 1);
        }
        lua_pop(L, 1);
    }
    lua_pop(L, 1);

    /* dependencies —— 数组，逐个取 */
    lua_getfield(L, -1, "dependencies");
    if (lua_istable(L, -1))
    {
        int abs = lua_absindex(L, -1);
        lua_pushnil(L);
        while (lua_next(L, abs) != 0)
        {
            if (lua_isstring(L, -1))
            {
                const char* dep = lua_tostring(L, -1);
                out_add(&o, "dependency", dep);
            }
            lua_pop(L, 1);
        }
    }
    lua_pop(L, 1);

    lua_pop(L, 1);   /* 那张表 */
    return 0;
}
