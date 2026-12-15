/* abi_check.c —— 把 C 侧的 ABI 布局导出给 Zig 侧比对。
 *
 * include/zilu_api_v1.h 与 include/zilu_api_v1.zig 是同一份 ABI 的两种写法，
 * 一旦有人只改了一边，两边的字段偏移就会错位 —— 那是最难查的一类 bug。
 * 这里把 C 侧的真实布局导出，Zig 侧在测试里逐字段比对。 */

#include "zilu_api_v1.h"

#include <stddef.h>

const size_t zilu_abi_api_size = sizeof(zilu_api_v1);

const size_t zilu_abi_api_offsets[] = {
    offsetof(zilu_api_v1, version),
    offsetof(zilu_api_v1, alloc),
    offsetof(zilu_api_v1, dealloc),
    offsetof(zilu_api_v1, arg_count),
    offsetof(zilu_api_v1, arg_is_string),
    offsetof(zilu_api_v1, arg_string),
    offsetof(zilu_api_v1, arg_number),
    offsetof(zilu_api_v1, arg_bool),
    offsetof(zilu_api_v1, ret_nil),
    offsetof(zilu_api_v1, ret_bool),
    offsetof(zilu_api_v1, ret_number),
    offsetof(zilu_api_v1, ret_string),
    offsetof(zilu_api_v1, ret_error),
};

const size_t zilu_abi_api_offset_count = sizeof(zilu_abi_api_offsets) / sizeof(zilu_abi_api_offsets[0]);

const size_t zilu_abi_func_size = sizeof(zilu_func);
const size_t zilu_abi_func_name_offset = offsetof(zilu_func, name);
const size_t zilu_abi_func_func_offset = offsetof(zilu_func, func);

const size_t zilu_abi_module_size = sizeof(zilu_module);
const size_t zilu_abi_module_name_offset = offsetof(zilu_module, name);
const size_t zilu_abi_module_funcs_offset = offsetof(zilu_module, funcs);
