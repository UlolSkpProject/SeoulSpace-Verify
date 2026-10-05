#include "native_api.h"

extern "C" __declspec(dllexport) void Init_seoulspace_verify_adjacency_native()
{
    VALUE root_module = rb_define_module("SeoulSpaceVerify");
    VALUE native_module = rb_define_module_under(root_module, "AdjacencyNative");
    rb_define_singleton_method(native_module, "load_batch", adjacency_native_load_batch, 1);
    rb_define_singleton_method(native_module, "start_check", adjacency_native_start_check, 2);
    rb_define_singleton_method(native_module, "get_progress", adjacency_native_get_progress, 0);
    rb_define_singleton_method(native_module, "get_results", adjacency_native_get_results, 0);
    rb_define_singleton_method(native_module, "clear_session", adjacency_native_clear_session, 0);
}
