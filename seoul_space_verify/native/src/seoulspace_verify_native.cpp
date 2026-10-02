#include "seoulspace_verify_native.h"

#include <iomanip>
#include <sstream>
#include <string>

VALUE native_vertices_to_string(VALUE self, VALUE vertices)
{
    (void)self;
    Check_Type(vertices, T_ARRAY);

    const long vertex_count = RARRAY_LEN(vertices);
    std::ostringstream output;
    output << std::setprecision(15);
    output << "Vertices (" << vertex_count << ")";

    for (long index = 0; index < vertex_count; ++index)
    {
        VALUE coordinates = rb_ary_entry(vertices, index);
        Check_Type(coordinates, T_ARRAY);

        if (RARRAY_LEN(coordinates) != 3)
        {
            rb_raise(
                rb_eArgError,
                "vertex at index %ld must contain exactly 3 coordinates",
                index);
        }

        const double x = NUM2DBL(rb_ary_entry(coordinates, 0));
        const double y = NUM2DBL(rb_ary_entry(coordinates, 1));
        const double z = NUM2DBL(rb_ary_entry(coordinates, 2));
        output << '\n' << index << ": (" << x << ", " << y << ", " << z << ')';
    }

    const std::string result = output.str();
    return rb_utf8_str_new(result.data(), static_cast<long>(result.size()));
}

void Init_seoulspace_verify_native()
{
    VALUE root_module = rb_define_module("SeoulSpaceVerify");
    VALUE native_module = rb_define_module_under(root_module, "Native");

    rb_define_singleton_method(
        native_module,
        "vertices_to_string",
        RUBY_METHOD_FUNC(native_vertices_to_string),
        1);
}
