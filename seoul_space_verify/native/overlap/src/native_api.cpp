#include "native_api.h"

#include "inspection_session.h"

#include <cmath>
#include <cstdint>
#include <exception>
#include <limits>
#include <string>
#include <vector>

namespace
{
using namespace SeoulSpaceVerifyNative;

InspectionSession& session()
{
    static InspectionSession value;
    return value;
}

CheckType check_type_from_value(VALUE value)
{
    Check_Type(value, T_STRING);
    const std::string type(RSTRING_PTR(value), static_cast<std::size_t>(RSTRING_LEN(value)));
    if (type == "modeling")
    {
        return CheckType::Modeling;
    }
    if (type == "rm")
    {
        return CheckType::RM;
    }
    if (type == "modeling_rm")
    {
        return CheckType::ModelingRM;
    }
    rb_raise(rb_eArgError, "overlap type must be modeling, rm, or modeling_rm");
    return CheckType::Modeling;
}

template <typename Function>
VALUE protect_native_call(Function&& function)
{
    try
    {
        return function();
    }
    catch (const std::invalid_argument& error)
    {
        rb_raise(rb_eArgError, "%s", error.what());
    }
    catch (const std::exception& error)
    {
        rb_raise(rb_eRuntimeError, "%s", error.what());
    }
    catch (...)
    {
        rb_raise(rb_eRuntimeError, "unknown native error");
    }
    return Qnil;
}

template <typename T>
VALUE vector_to_binary_string(const std::vector<T>& values)
{
    if (values.empty())
    {
        return rb_str_new("", 0);
    }
    const std::size_t byte_count = values.size() * sizeof(T);
    if (byte_count > static_cast<std::size_t>(std::numeric_limits<long>::max()))
    {
        rb_raise(rb_eRangeError, "native overlap buffer is too large");
    }
    return rb_str_new(reinterpret_cast<const char*>(values.data()), static_cast<long>(byte_count));
}

VALUE load_batch(VALUE buffer, bool modeling)
{
    Check_Type(buffer, T_STRING);
    const auto* data = reinterpret_cast<const std::uint8_t*>(RSTRING_PTR(buffer));
    const std::size_t size = static_cast<std::size_t>(RSTRING_LEN(buffer));
    return protect_native_call([&]() {
        const std::size_t count = modeling
            ? session().load_modeling_batch(data, size)
            : session().load_rm_batch(data, size);
        return ULL2NUM(static_cast<unsigned long long>(count));
    });
}

VALUE start_check(CheckType type, VALUE thin_threshold_value, VALUE direct_overlap_threshold_value)
{
    const double thin_threshold = NUM2DBL(thin_threshold_value);
    const double direct_overlap_threshold = NUM2DBL(direct_overlap_threshold_value);
    if (!std::isfinite(thin_threshold) || thin_threshold <= 0.0)
    {
        rb_raise(rb_eArgError, "overlap thin threshold must be finite and positive");
    }
    if (!std::isfinite(direct_overlap_threshold) || direct_overlap_threshold <= thin_threshold)
    {
        rb_raise(rb_eArgError, "direct overlap threshold must be greater than the thin threshold");
    }
    return protect_native_call([&]() {
        session().start_check(type, thin_threshold, direct_overlap_threshold);
        return Qtrue;
    });
}
} // namespace

VALUE native_load_modeling_batch(VALUE self, VALUE buffer)
{
    (void)self;
    return load_batch(buffer, true);
}

VALUE native_load_rm_batch(VALUE self, VALUE buffer)
{
    (void)self;
    return load_batch(buffer, false);
}

VALUE native_check_modeling_overlap(VALUE self, VALUE thin_threshold, VALUE direct_overlap_threshold)
{
    (void)self;
    return start_check(CheckType::Modeling, thin_threshold, direct_overlap_threshold);
}

VALUE native_check_rm_overlap(VALUE self, VALUE thin_threshold, VALUE direct_overlap_threshold)
{
    (void)self;
    return start_check(CheckType::RM, thin_threshold, direct_overlap_threshold);
}

VALUE native_check_modeling_rm_overlap(VALUE self, VALUE thin_threshold, VALUE direct_overlap_threshold)
{
    (void)self;
    return start_check(CheckType::ModelingRM, thin_threshold, direct_overlap_threshold);
}

VALUE native_get_progress(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        const ProgressSnapshot progress = session().get_progress();
        VALUE result = rb_hash_new();
        rb_hash_aset(result, ID2SYM(rb_intern("current")), ULL2NUM(progress.current));
        rb_hash_aset(result, ID2SYM(rb_intern("total")), ULL2NUM(progress.total));
        rb_hash_aset(result, ID2SYM(rb_intern("running")), progress.running ? Qtrue : Qfalse);
        rb_hash_aset(result, ID2SYM(rb_intern("completed")), progress.completed ? Qtrue : Qfalse);
        if (progress.completed)
        {
            rb_hash_aset(result, ID2SYM(rb_intern("overlap_count")), ULL2NUM(progress.overlap_count));
            rb_hash_aset(
                result,
                ID2SYM(rb_intern("non_positive_volume_count")),
                ULL2NUM(progress.statistics.non_positive_volume_count)
            );
            rb_hash_aset(result, ID2SYM(rb_intern("thin_count")), ULL2NUM(progress.statistics.thin_count));
            rb_hash_aset(result, ID2SYM(rb_intern("thick_count")), ULL2NUM(progress.statistics.thick_count));
            rb_hash_aset(
                result,
                ID2SYM(rb_intern("direct_overlap_count")),
                ULL2NUM(progress.statistics.direct_overlap_count)
            );
            rb_hash_aset(
                result,
                ID2SYM(rb_intern("uncertain_count")),
                ULL2NUM(progress.statistics.uncertain_count)
            );
            rb_hash_aset(result, ID2SYM(rb_intern("failed_count")), ULL2NUM(progress.statistics.failed_count));
            VALUE keys = rb_ary_new_capa(static_cast<long>(progress.overlap_keys.size()));
            for (const std::string& key : progress.overlap_keys)
            {
                rb_ary_push(keys, rb_str_new(key.data(), static_cast<long>(key.size())));
            }
            rb_hash_aset(result, ID2SYM(rb_intern("overlap_keys")), keys);

            VALUE direct_keys = rb_ary_new_capa(static_cast<long>(progress.direct_overlap_keys.size()));
            for (const std::string& key : progress.direct_overlap_keys)
            {
                rb_ary_push(direct_keys, rb_str_new(key.data(), static_cast<long>(key.size())));
            }
            rb_hash_aset(result, ID2SYM(rb_intern("direct_overlap_keys")), direct_keys);
        }
        return result;
    });
}

VALUE native_release_solid_pools(VALUE self)
{
    (void)self;
    return protect_native_call([]() { return session().release_solid_pools() ? Qtrue : Qfalse; });
}

VALUE native_get_overlap(VALUE self, VALUE type_value, VALUE pair_key_value)
{
    (void)self;
    Check_Type(pair_key_value, T_STRING);
    const CheckType type = check_type_from_value(type_value);
    const std::string key(RSTRING_PTR(pair_key_value), static_cast<std::size_t>(RSTRING_LEN(pair_key_value)));
    return protect_native_call([&]() {
        const OverlapResult* result = session().get_overlap(type, key);
        if (!result)
        {
            return Qnil;
        }
        VALUE value = rb_ary_new_capa(4);
        rb_ary_push(value, DBL2NUM(result->volume));
        rb_ary_push(value, vector_to_binary_string(result->vertices));
        rb_ary_push(value, vector_to_binary_string(result->triangles));
        rb_ary_push(value, result->direct_overlap ? Qtrue : Qfalse);
        return value;
    });
}

VALUE native_clear_session(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        session().clear();
        return Qtrue;
    });
}
