/* lua_bridge.inc —— 一层薄桥，让 Zig 侧能同时对上普通 Lua 与 Luau。
 *
 * 两个坑：
 *
 * 1. **链接方式不同。** 普通 Lua 的头文件不带 `extern "C"` —— C++ 消费者要自己
 *    包一层，否则引用的符号是 C++ 名字修饰的，跟 C 编译出来的 liblua 对不上。
 *    Luau 那边不需要：它的 VM 本来就是 C++ 编的，修饰名才是对的。
 *
 * 2. **符号集不同。** Lua 5.1 有 `lua_tonumber`、5.4 把它变成了宏
 *    （底层是 `lua_tonumberx`）；`lua_getallocf` 是 5.2 才有的。
 *    所以同一个库编出来不能两边的宿主都用 —— 要按宿主分版本编。
 *
 * 这份桥源码**只写一遍**，按不同的 lua.h 编几遍：
 *
 *   - 编 Lua 5.1 头文件 → zilu.so 给 Lua 5.1 用
 *   - 编 Lua 5.3 / 5.4 / 5.5 头文件 → 给对应版本用
 *   - 编 Luau 头文件   → 给 Luau 用
 *
 * 桥对外的名字（zilu_lua_*）在几个版本里都一样，Zig 侧只认这些名字。
 */

// 普通 Lua：自己包一层 extern "C"，让引用的是 C 链接的符号
#ifdef ZILU_LUAU
#include "lua.h"
#include "lualib.h"
#else
extern "C" {
#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"
}
#endif

// 5.3 以后 lua_tonumber 都是 lua_tonumberx 的宏；只有 5.1 还是老样子
#if defined(ZILU_LUA53) || defined(ZILU_LUA54) || defined(ZILU_LUA55) || defined(ZILU_LUAU)
#define ZILU_MODERN 1
#endif

#if defined(ZILU_MODERN)
#define ZILU_TONUMBER(L, i) lua_tonumberx(L, i, NULL)
#else
#define ZILU_TONUMBER(L, i) lua_tonumber(L, i)
#endif

// Luau 的 lua_pushcclosure 多一个 debugname 参数
#ifdef ZILU_LUAU
#define ZILU_PUSH_CCLOSURE(L, fn, n) lua_pushcclosure(L, fn, "zilu", n)
#else
#define ZILU_PUSH_CCLOSURE(L, fn, n) lua_pushcclosure(L, fn, n)
#endif

extern "C" {

lua_State* zilu_luaL_newstate(void)
{
    return luaL_newstate();
}

void zilu_lua_close(lua_State* L)
{
    lua_close(L);
}

void zilu_luaL_openlibs(lua_State* L)
{
    luaL_openlibs(L);
}

int zilu_lua_gettop(lua_State* L)
{
    return lua_gettop(L);
}

void zilu_lua_settop(lua_State* L, int idx)
{
    lua_settop(L, idx);
}

void zilu_lua_pushvalue(lua_State* L, int idx)
{
    lua_pushvalue(L, idx);
}

void zilu_lua_pushnil(lua_State* L)
{
    lua_pushnil(L);
}

void zilu_lua_pushnumber(lua_State* L, double n)
{
    lua_pushnumber(L, n);
}

void zilu_lua_pushboolean(lua_State* L, int b)
{
    lua_pushboolean(L, b);
}

void zilu_lua_pushlstring(lua_State* L, const char* s, size_t len)
{
    lua_pushlstring(L, s, len);
}

void zilu_lua_pushstring(lua_State* L, const char* s)
{
    lua_pushstring(L, s);
}

void zilu_lua_pushcclosure(lua_State* L, lua_CFunction func, int n)
{
    ZILU_PUSH_CCLOSURE(L, func, n);
}

void zilu_lua_createtable(lua_State* L, int narr, int nrec)
{
    lua_createtable(L, narr, nrec);
}

int zilu_lua_getfield(lua_State* L, int idx, const char* k)
{
#ifdef ZILU_LUAU
    return lua_getfield(L, idx, k);
#else
    // Lua 5.1 的 lua_getfield 返回 void —— 值已经压栈了，类型自己查
    lua_getfield(L, idx, k);
    return lua_type(L, -1);
#endif
}

void zilu_lua_setfield(lua_State* L, int idx, const char* k)
{
    lua_setfield(L, idx, k);
}

void zilu_lua_settable(lua_State* L, int idx)
{
    lua_settable(L, idx);
}

void zilu_lua_remove(lua_State* L, int idx)
{
    lua_remove(L, idx);
}

void zilu_lua_pushlightuserdata(lua_State* L, void* p)
{
    lua_pushlightuserdata(L, p);
}

void* zilu_lua_touserdata(lua_State* L, int idx)
{
    return lua_touserdata(L, idx);
}

// 把第 n 个上值压到栈顶（名字被丢掉）
void zilu_lua_getupvalue(lua_State* L, int funcindex, int n)
{
    lua_getupvalue(L, funcindex, n);
}

// 第 n 个上值在栈上的位置
int zilu_lua_upvalueindex(int n)
{
    return lua_upvalueindex(n);
}

void zilu_lua_rawseti(lua_State* L, int idx, int n)
{
    lua_rawseti(L, idx, n);
}

int zilu_lua_rawgeti(lua_State* L, int idx, int n)
{
#ifdef ZILU_LUAU
    return lua_rawgeti(L, idx, n);
#else
    lua_rawgeti(L, idx, n);
    return lua_type(L, -1);
#endif
}

int zilu_lua_absindex(lua_State* L, int idx)
{
    // Lua 5.1 没有 lua_absindex —— 自己算
    if (idx > 0 || idx <= LUA_REGISTRYINDEX)
        return idx;
    return lua_gettop(L) + idx + 1;
}

int zilu_lua_next(lua_State* L, int idx)
{
    return lua_next(L, idx);
}

const char* zilu_lua_tolstring(lua_State* L, int idx, size_t* len)
{
    return lua_tolstring(L, idx, len);
}

double zilu_lua_tonumber(lua_State* L, int idx)
{
    return ZILU_TONUMBER(L, idx);
}

int zilu_lua_toboolean(lua_State* L, int idx)
{
    return lua_toboolean(L, idx);
}

int zilu_lua_type(lua_State* L, int idx)
{
    return lua_type(L, idx);
}

// 类型常量：**不能硬编码**。Luau 的枚举里多了一个 LUA_TVECTOR，
// 跟普通 Lua 的编号对不上 —— 常量必须由看到头文件的那一侧给出。
int zilu_lua_isnoneornil(lua_State* L, int idx)
{
    // 5.4 对"不存在的下标"返回 LUA_TNONE（-1），5.1 与 Luau 返回 LUA_TNIL ——
    // 直接比 LUA_TNIL 会漏掉 5.4 的那一档。先看栈顶。
    if (idx > 0 && idx > lua_gettop(L))
        return 1;
    return lua_type(L, idx) == LUA_TNIL;
}

int zilu_lua_type_nil(void)
{
    return LUA_TNIL;
}

int zilu_lua_type_boolean(void)
{
    return LUA_TBOOLEAN;
}

int zilu_lua_type_number(void)
{
    return LUA_TNUMBER;
}

int zilu_lua_type_string(void)
{
    return LUA_TSTRING;
}

int zilu_lua_type_table(void)
{
    return LUA_TTABLE;
}

void zilu_lua_error(lua_State* L)
{
    // lua_error 不会返回：它直接长跳转抛出。
    // 普通 Lua 返回 int，Luau 是 noreturn —— 两边都当 void 处理。
    lua_error(L);
}

const char* zilu_luaL_checklstring(lua_State* L, int idx, size_t* len)
{
    return luaL_checklstring(L, idx, len);
}

double zilu_luaL_checknumber(lua_State* L, int idx)
{
    return luaL_checknumber(L, idx);
}

const char* zilu_luaL_optlstring(lua_State* L, int idx, const char* def, size_t* len)
{
    return luaL_optlstring(L, idx, def, len);
}

double zilu_luaL_optnumber(lua_State* L, int idx, double def)
{
    return luaL_optnumber(L, idx, def);
}

lua_Alloc zilu_lua_getallocf(lua_State* L, void** ud)
{
#if defined(ZILU_MODERN)
    return lua_getallocf(L, ud);
#else
    // Lua 5.1 没有 lua_getallocf（5.2 才有）。引用它会让模块在 5.1 宿主里
    // 根本加载不了 —— 拿不到宿主分配器就返回 NULL，库退回自己的分配器。
    (void)L;
    if (ud)
        *ud = NULL;
    return NULL;
#endif
}

} // extern "C"
