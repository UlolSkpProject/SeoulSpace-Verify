#include "native_api.h"

#include "inspection_session.h"

#include <cstdint>
#include <exception>
#include <limits>
#include <sstream>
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

const char* check_type_name(CheckType type)
{
    if (type == CheckType::Modeling)
    {
        return "modeling";
    }
    if (type == CheckType::RM)
    {
        return "rm";
    }
    return "modeling_rm";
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

VALUE start_check(CheckType type)
{
    return protect_native_call([&]() {
        session().start_check(type);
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

VALUE native_check_modeling_overlap(VALUE self)
{
    (void)self;
    return start_check(CheckType::Modeling);
}

VALUE native_check_rm_overlap(VALUE self)
{
    (void)self;
    return start_check(CheckType::RM);
}

VALUE native_check_modeling_rm_overlap(VALUE self)
{
    (void)self;
    return start_check(CheckType::ModelingRM);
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
            rb_hash_aset(result, ID2SYM(rb_intern("failed_count")), ULL2NUM(progress.failed_count));
            rb_hash_aset(result, ID2SYM(rb_intern("worker_count")), UINT2NUM(progress.worker_count));
            rb_hash_aset(result, ID2SYM(rb_intern("elapsed_ms")), ULL2NUM(progress.elapsed_ms));
            VALUE keys = rb_ary_new_capa(static_cast<long>(progress.overlap_keys.size()));
            for (const std::string& key : progress.overlap_keys)
            {
                rb_ary_push(keys, rb_str_new(key.data(), static_cast<long>(key.size())));
            }
            rb_hash_aset(result, ID2SYM(rb_intern("overlap_keys")), keys);
            if (progress.diagnostics_pending)
            {
                std::ostringstream output;
                output << "[NativeOverlap] type=" << check_type_name(progress.type)
                       << " total=" << progress.total
                       << " processed=" << progress.current
                       << " overlap=" << progress.overlap_count
                       << " failed=" << progress.failed_count
                       << " workers=" << progress.worker_count
                       << " elapsed_ms=" << progress.elapsed_ms;
                rb_warn("%s", output.str().c_str());
            }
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
        VALUE value = rb_ary_new_capa(3);
        rb_ary_push(value, DBL2NUM(result->volume));
        rb_ary_push(value, vector_to_binary_string(result->vertices));
        rb_ary_push(value, vector_to_binary_string(result->triangles));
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
