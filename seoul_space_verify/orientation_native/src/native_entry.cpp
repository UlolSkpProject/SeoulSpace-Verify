#include "native_api.h"

extern "C" __declspec(dllexport) void Init_seoulspace_verify_orientation_native()
{
    VALUE root_module = rb_define_module("SeoulSpaceVerify");
    VALUE native_module = rb_define_module_under(root_module, "OrientationNative");
    rb_define_singleton_method(native_module, "load_batch", orientation_native_load_batch, 1);
    rb_define_singleton_method(native_module, "start_check", orientation_native_start_check, 0);
    rb_define_singleton_method(native_module, "get_progress", orientation_native_get_progress, 0);
    rb_define_singleton_method(native_module, "get_results", orientation_native_get_results, 0);
    rb_define_singleton_method(native_module, "clear_session", orientation_native_clear_session, 0);
}
