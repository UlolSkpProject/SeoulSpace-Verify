#include "native_api.h"

#include "adjacency_session.h"

#include <cstdint>
#include <exception>
#include <string>

namespace
{
using namespace SeoulSpaceVerifyAdjacencyNative;

AdjacencySession& session()
{
    static AdjacencySession value;
    return value;
}

template <typename Function>
VALUE protect_native_call(Function&& function)
{
    try
    {
        return function();
    }
    catch (const std::exception& error)
    {
        rb_raise(rb_eRuntimeError, "%s", error.what());
    }
    catch (...)
    {
        rb_raise(rb_eRuntimeError, "unknown adjacency native error");
    }
    return Qnil;
}
} // namespace

VALUE adjacency_native_load_batch(VALUE self, VALUE buffer)
{
    (void)self;
    Check_Type(buffer, T_STRING);
    const auto* data = reinterpret_cast<const std::uint8_t*>(RSTRING_PTR(buffer));
    const std::size_t size = static_cast<std::size_t>(RSTRING_LEN(buffer));
    return protect_native_call([data, size]() { return ULL2NUM(session().load_batch(data, size)); });
}

VALUE adjacency_native_start_check(VALUE self, VALUE length_tolerance, VALUE normal_tolerance)
{
    (void)self;
    const double length = NUM2DBL(length_tolerance);
    const double normal = NUM2DBL(normal_tolerance);
    return protect_native_call([length, normal]() {
        session().start_check(length, normal);
        return Qtrue;
    });
}

VALUE adjacency_native_get_progress(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        const ProgressSnapshot progress = session().get_progress();
        VALUE result = rb_hash_new();
        rb_hash_aset(result, ID2SYM(rb_intern("current")), ULL2NUM(progress.current));
        rb_hash_aset(result, ID2SYM(rb_intern("total")), ULL2NUM(progress.total));
        rb_hash_aset(result, ID2SYM(rb_intern("running")), progress.running ? Qtrue : Qfalse);
        rb_hash_aset(result, ID2SYM(rb_intern("completed")), progress.completed ? Qtrue : Qfalse);
        return result;
    });
}

VALUE adjacency_native_get_results(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        const AdjacencySession::ResultTable results = session().get_results();
        VALUE output = rb_hash_new();
        for (const auto& entry : results)
        {
            VALUE key = rb_str_new(entry.first.data(), static_cast<long>(entry.first.size()));
            VALUE value = rb_hash_new();
            rb_hash_aset(value, ID2SYM(rb_intern("adjacent_count")), ULL2NUM(entry.second.adjacent_count));
            VALUE target_keys = rb_ary_new_capa(static_cast<long>(entry.second.adjacent_target_keys.size()));
            for (const std::string& target_key : entry.second.adjacent_target_keys)
            {
                rb_ary_push(target_keys, rb_str_new(target_key.data(), static_cast<long>(target_key.size())));
            }
            rb_hash_aset(value, ID2SYM(rb_intern("adjacent_target_keys")), target_keys);
            rb_hash_aset(output, key, value);
        }
        return output;
    });
}

VALUE adjacency_native_clear_session(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        session().clear();
        return Qtrue;
    });
}
