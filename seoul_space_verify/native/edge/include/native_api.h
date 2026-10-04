#pragma once

#include <ruby.h>

VALUE edge_native_load_batch(VALUE self, VALUE buffer);
VALUE edge_native_start_check(VALUE self);
VALUE edge_native_get_progress(VALUE self);
VALUE edge_native_get_results(VALUE self);
VALUE edge_native_get_edge_ids(VALUE self, VALUE type);
VALUE edge_native_clear_session(VALUE self);
