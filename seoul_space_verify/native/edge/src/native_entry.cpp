#include "native_api.h"

extern "C" __declspec(dllexport) void Init_seoulspace_verify_edge_native()
{
    VALUE root_module = rb_define_module("SeoulSpaceVerify");
    VALUE native_module = rb_define_module_under(root_module, "EdgeNative");
    rb_define_singleton_method(native_module, "load_batch", edge_native_load_batch, 1);
    rb_define_singleton_method(native_module, "start_check", edge_native_start_check, 0);
    rb_define_singleton_method(native_module, "get_progress", edge_native_get_progress, 0);
    rb_define_singleton_method(native_module, "get_results", edge_native_get_results, 0);
    rb_define_singleton_method(native_module, "get_edge_ids", edge_native_get_edge_ids, 1);
    rb_define_singleton_method(native_module, "clear_session", edge_native_clear_session, 0);
}
