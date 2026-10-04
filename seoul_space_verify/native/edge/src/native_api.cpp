#include "native_api.h"

#include "edge_session.h"

#include <cstdint>
#include <exception>
#include <stdexcept>
#include <string>
#include <vector>

namespace
{
using namespace SeoulSpaceVerifyEdgeNative;

EdgeSession& session()
{
    static EdgeSession value;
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
        rb_raise(rb_eRuntimeError, "unknown edge native error");
    }
    return Qnil;
}
} // namespace

VALUE edge_native_load_batch(VALUE self, VALUE buffer)
{
    (void)self;
    Check_Type(buffer, T_STRING);
    const auto* data = reinterpret_cast<const std::uint8_t*>(RSTRING_PTR(buffer));
    const std::size_t size = static_cast<std::size_t>(RSTRING_LEN(buffer));
    return protect_native_call([&]() {
        return ULL2NUM(static_cast<unsigned long long>(session().load_batch(data, size)));
    });
}

VALUE edge_native_start_check(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        session().start_check();
        return Qtrue;
    });
}

VALUE edge_native_get_progress(VALUE self)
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
        rb_hash_aset(result, ID2SYM(rb_intern("elapsed_us")), ULL2NUM(progress.elapsed_us));
        return result;
    });
}

VALUE edge_native_get_results(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        const EdgeSession::ResultTable results = session().get_results();
        VALUE output = rb_hash_new();
        for (const auto& entry : results)
        {
            VALUE geometry_result = rb_hash_new();
            VALUE soft = rb_ary_new_capa(static_cast<long>(entry.second.soft_edge_ids.size()));
            for (std::uint64_t edge_id : entry.second.soft_edge_ids)
            {
                rb_ary_push(soft, ULL2NUM(edge_id));
            }
            rb_hash_aset(
                geometry_result,
                ID2SYM(rb_intern("unnecessary_edge_count")),
                ULL2NUM(entry.second.unnecessary_edge_ids.size())
            );
            rb_hash_aset(geometry_result, ID2SYM(rb_intern("soft_edge")), soft);
            VALUE key = rb_str_new(entry.first.data(), static_cast<long>(entry.first.size()));
            rb_hash_aset(output, key, geometry_result);
        }
        return output;
    });
}

VALUE edge_native_get_edge_ids(VALUE self, VALUE type)
{
    (void)self;
    return protect_native_call([&]() {
        VALUE type_string = rb_obj_as_string(type);
        const std::string requested_type(RSTRING_PTR(type_string), static_cast<std::size_t>(RSTRING_LEN(type_string)));
        const std::vector<std::uint64_t> edge_ids = session().get_edge_ids(requested_type);
        VALUE output = rb_ary_new_capa(static_cast<long>(edge_ids.size()));
        for (std::uint64_t edge_id : edge_ids)
        {
            rb_ary_push(output, ULL2NUM(edge_id));
        }
        return output;
    });
}

VALUE edge_native_clear_session(VALUE self)
{
    (void)self;
    return protect_native_call([]() {
        session().clear();
        return Qtrue;
    });
}
