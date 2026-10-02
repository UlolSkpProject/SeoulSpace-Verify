#include "native_api.h"

extern "C" __declspec(dllexport) void Init_seoulspace_verify_native()
{
    VALUE root_module = rb_define_module("SeoulSpaceVerify");
    VALUE native_module = rb_define_module_under(root_module, "Native");
    rb_define_singleton_method(native_module, "load_modeling_batch", native_load_modeling_batch, 1);
    rb_define_singleton_method(native_module, "load_rm_batch", native_load_rm_batch, 1);
    rb_define_singleton_method(native_module, "check_modeling_overlap", native_check_modeling_overlap, 0);
    rb_define_singleton_method(native_module, "check_rm_overlap", native_check_rm_overlap, 0);
    rb_define_singleton_method(native_module, "check_modeling_rm_overlap", native_check_modeling_rm_overlap, 0);
    rb_define_singleton_method(native_module, "get_progress", native_get_progress, 0);
    rb_define_singleton_method(native_module, "release_solid_pools", native_release_solid_pools, 0);
    rb_define_singleton_method(native_module, "get_overlap", native_get_overlap, 2);
    rb_define_singleton_method(native_module, "clear_session", native_clear_session, 0);
}
