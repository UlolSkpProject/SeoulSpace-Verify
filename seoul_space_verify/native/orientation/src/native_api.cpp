#include "native_api.h"

#include "orientation_session.h"

#include <cstdint>
#include <exception>
#include <limits>
#include <stdexcept>
#include <string>

namespace
{
using namespace SeoulSpaceVerifyOrientationNative;

OrientationSession& session()
{
    static OrientationSession value;
    return value;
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
        rb_raise(rb_eRuntimeError, "unknown orientation native error");
    }
    return Qnil;
}
} // namespace

VALUE orientation_native_load_batch(VALUE self, VALUE buffer)
{
    (void)self;
    Check_Type(buffer, T_STRING);
    const auto* data = reinterpret_cast<const std::uint8_t*>(RSTRING_PTR(buffer));
    const std::size_t size = static_cast<std::size_t>(RSTRING_LEN(buffer));
    return protect_native_call([&]() {
        return ULL2NUM(static_cast<unsigned long long>(session().load_batch(data, size)));
    });
}

VALUE orientation_native_start_check(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        session().start_check();
        return Qtrue;
    });
}

VALUE orientation_native_get_progress(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        const ProgressSnapshot progress = session().get_progress();
        VALUE result = rb_hash_new();
        rb_hash_aset(result, ID2SYM(rb_intern("current")), ULL2NUM(progress.current));
        rb_hash_aset(result, ID2SYM(rb_intern("total")), ULL2NUM(progress.total));
        rb_hash_aset(result, ID2SYM(rb_intern("running")), progress.running ? Qtrue : Qfalse);
        rb_hash_aset(result, ID2SYM(rb_intern("completed")), progress.completed ? Qtrue : Qfalse);
        rb_hash_aset(result, ID2SYM(rb_intern("worker_count")), UINT2NUM(progress.worker_count));
        rb_hash_aset(result, ID2SYM(rb_intern("elapsed_ms")), ULL2NUM(progress.elapsed_ms));
        return result;
    });
}

VALUE orientation_native_get_results(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        const OrientationSession::ResultTable results = session().get_results();
        VALUE result = rb_hash_new();
        for (const auto& entry : results)
        {
            VALUE face_ids = rb_ary_new_capa(static_cast<long>(entry.second.size()));
            for (std::uint64_t face_id : entry.second)
            {
                rb_ary_push(face_ids, ULL2NUM(face_id));
            }
            VALUE key = rb_str_new(entry.first.data(), static_cast<long>(entry.first.size()));
            rb_hash_aset(result, key, face_ids);
        }
        return result;
    });
}

VALUE orientation_native_clear_session(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        session().clear();
        return Qtrue;
    });
}
