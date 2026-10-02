#pragma once

#include <ruby.h>

VALUE orientation_native_load_batch(VALUE self, VALUE buffer);
VALUE orientation_native_start_check(VALUE self);
VALUE orientation_native_get_progress(VALUE self);
VALUE orientation_native_get_results(VALUE self);
VALUE orientation_native_clear_session(VALUE self);
