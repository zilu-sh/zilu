/* zilu_api_v1.h — zilu 宿主与插件之间的 ABI。
 *
 * 纯 C 头文件：插件只需要包含它，不需要 Luau 头文件，也不需要知道宿主用什么语言实现。
 * 宿主侧把 lua_State 完全藏起来，插件只通过下表的函数指针接触世界。
 */

#ifndef ZILU_API_V1_H
#define ZILU_API_V1_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ZILU_ABI_VERSION 1

/* 宿主 Lua 状态的不透明句柄。插件永远拿不到 lua_State。 */
typedef struct zilu_state zilu_state;

/* 插件实现的 Lua 函数。返回值通过 zilu_api_v1 的 ret_* 给出。 */
typedef int (*zilu_luafn)(zilu_state* state, void* userdata);

/* 宿主提供给插件的函数指针表。版本不匹配时宿主拒绝加载插件。 */
typedef struct zilu_api_v1 {
    uint32_t version; /* 必须等于 ZILU_ABI_VERSION */

    /* 内存：宿主分配，插件在不再需要时负责 dealloc。 */
    void* (*alloc)(size_t size);
    void (*dealloc)(void* ptr, size_t size);

    /* 参数读取，索引从 1 开始。 */
    int (*arg_count)(zilu_state* state);
    int (*arg_is_string)(zilu_state* state, int idx);
    const char* (*arg_string)(zilu_state* state, int idx, size_t* len);
    double (*arg_number)(zilu_state* state, int idx);
    int (*arg_bool)(zilu_state* state, int idx);

    /* 返回值：一次调用恰好给出一个。 */
    void (*ret_nil)(zilu_state* state);
    void (*ret_bool)(zilu_state* state, int value);
    void (*ret_number)(zilu_state* state, double value);
    void (*ret_string)(zilu_state* state, const char* bytes, size_t len);

    /* 报错。调用后插件必须立即返回：宿主会在插件栈帧退出后再向 Luau 抛错，
     * 这样异常不会穿过插件自己的栈帧。 */
    void (*ret_error)(zilu_state* state, const char* message);
} zilu_api_v1;

/* 插件导出的一张函数表，名字要与模块里的成员一一对应。 */
typedef struct zilu_func {
    const char* name;
    zilu_luafn func;
} zilu_func;

typedef struct zilu_module {
    const char* name;       /* 模块名，例如 "zilu.fs" */
    const zilu_func* funcs; /* 以 {NULL, NULL} 结尾 */
} zilu_module;

/* 插件入口：返回 0 表示成功，并通过 out 交出模块描述符。
 * 描述符与其中的函数指针必须在插件卸载前一直有效。 */
typedef int (*zilu_plugin_init_fn)(const zilu_api_v1* api, const zilu_module** out);

#define ZILU_PLUGIN_INIT_SYMBOL "zilu_plugin_init"

#ifdef __cplusplus
}
#endif

#endif /* ZILU_API_V1_H */
