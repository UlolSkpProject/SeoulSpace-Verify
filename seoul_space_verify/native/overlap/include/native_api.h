#pragma once

#include <ruby.h>

VALUE native_load_modeling_batch(VALUE self, VALUE buffer);
VALUE native_load_rm_batch(VALUE self, VALUE buffer);
VALUE native_check_modeling_overlap(VALUE self, VALUE thin_threshold, VALUE direct_overlap_threshold);
VALUE native_check_rm_overlap(VALUE self, VALUE thin_threshold, VALUE direct_overlap_threshold);
VALUE native_check_modeling_rm_overlap(VALUE self, VALUE thin_threshold, VALUE direct_overlap_threshold);
VALUE native_get_progress(VALUE self);
VALUE native_release_solid_pools(VALUE self);
VALUE native_get_overlap(VALUE self, VALUE type, VALUE pair_key);
VALUE native_clear_session(VALUE self);
