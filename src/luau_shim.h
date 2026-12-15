/* luau_shim.h — 宿主侧调用 C++ 实现的桥。Zig 侧只看得见这个头文件。 */

#ifndef ZILU_LUAU_SHIM_H
#define ZILU_LUAU_SHIM_H

#include "zilu_api_v1.h"

#ifdef __cplusplus
extern "C" {
#endif

/* 新建一个 Lua 状态。sandboxed 非 0 时不开放 os/debug 等会泄漏宿主信息的库，
 * 并且 require("zilu.*") 会被拒绝。 */
zilu_state* zilu_state_open(int sandboxed);
void zilu_state_close(zilu_state* state);

/* 编译并执行一段 Luau 源码。返回 0 表示成功；失败时把错误信息写进 err。 */
int zilu_state_run(zilu_state* state, const char* source, size_t len, const char* chunkname, char* err, size_t errcap);

/* 注册一个插件。init_fn 由宿主从动态库里查到符号后传进来。 */
int zilu_plugin_register(zilu_state* state, zilu_plugin_init_fn init_fn, char* err, size_t errcap);

#ifdef __cplusplus
}
#endif

#endif /* ZILU_LUAU_SHIM_H */
