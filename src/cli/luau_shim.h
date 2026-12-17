/* luau_shim.h —— 命令行宿主侧的桥。
 *
 * 宿主（Zig）看不到 lua_State：脚本要用的 zilu 库由 open_module 回调打开，
 * 打开之后 require("zilu") 就能拿到它。 */

#ifndef ZILU_LUAU_SHIM_H
#define ZILU_LUAU_SHIM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct lua_State lua_State;
typedef struct zilu_state zilu_state;

/* 打开一个模块的回调 —— 签名与 luaopen_zilu_xxx 一样。 */
typedef int (*zilu_luaopen_fn)(lua_State*);

/* 要预载进宿主状态的模块。 */
typedef struct zilu_module_entry {
    const char* name;   /* "csv" —— 聚合表里的字段名 */
    zilu_luaopen_fn init;
} zilu_module_entry;

/* 新建一个 Lua 状态。
 * sandboxed 非 0 时不开 os/debug，也不加载任何模块 —— 纯计算。
 * modules 为 NULL 时不加载任何宿主模块。
 * 预载的模块会聚成一张表放在 require("zilu") 里。 */
zilu_state* zilu_state_open(int sandboxed, const zilu_module_entry* modules, size_t module_count);
void zilu_state_close(zilu_state* state);

/* 编译并执行一段 Luau 源码。返回 0 表示成功；失败时把错误信息写进 err。 */
int zilu_state_run(zilu_state* state, const char* source, size_t len, const char* chunkname, char* err, size_t errcap);

/* 求值一个 rockspec（它就是一段 Lua 代码），把关心的字段取出来。
 *
 * 输出是每行 "键\t值"，键名固定：
 *   package / version / source.url / build.type / build.modules.<名字>
 *   build.install.lib.<名字> / dependency
 *
 * 返回 0 表示成功；失败时把错误信息写进 err。 */
int zilu_state_eval_rockspec(zilu_state* state, const char* source, size_t len, char* out, size_t outcap, char* err, size_t errcap);

#ifdef __cplusplus
}
#endif

#endif /* ZILU_LUAU_SHIM_H */
