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

/* 打开宿主模块的回调 —— 签名与 luaopen_zilu 一样。 */
typedef int (*zilu_luaopen_fn)(lua_State*);

/* 新建一个 Lua 状态。
 * sandboxed 非 0 时不开 os/debug，也不加载 zilu 库 —— 纯计算。
 * open_module 为 NULL 时不加载任何宿主模块。 */
zilu_state* zilu_state_open(int sandboxed, zilu_luaopen_fn open_module);
void zilu_state_close(zilu_state* state);

/* 编译并执行一段 Luau 源码。返回 0 表示成功；失败时把错误信息写进 err。 */
int zilu_state_run(zilu_state* state, const char* source, size_t len, const char* chunkname, char* err, size_t errcap);

#ifdef __cplusplus
}
#endif

#endif /* ZILU_LUAU_SHIM_H */
