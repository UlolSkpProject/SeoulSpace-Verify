# frozen_string_literal: true

module SeoulSpaceVerify
  module WorldFaceGeometry
    NORMAL_EPSILON_SQUARED = 1.0e-24
    SINGULAR_RELATIVE_EPSILON = 1.0e-12

    module_function

    # SketchUp's local plane is canonical; world vertices are not re-fitted.
    def world_plane(face, transformation)
      coefficients = Array(face.plane).map { |value| Float(value) }
      unless coefficients.length == 4 && coefficients.all?(&:finite?)
        raise ArgumentError, 'Face has an invalid local plane.'
      end

      plane_normal = coefficients.first(3)
      plane_length_squared = dot_product(plane_normal, plane_normal)
      unless plane_length_squared.finite? && plane_length_squared > NORMAL_EPSILON_SQUARED
        raise ArgumentError, 'Face local plane is degenerate.'
      end

      first_vertex = face.outer_loop.vertices.first
      raise ArgumentError, 'Face has no outer-loop vertex.' unless first_vertex

      position = first_vertex.position
      local_point = [position.x.to_f, position.y.to_f, position.z.to_f]
      unless local_point.all?(&:finite?)
        raise ArgumentError, 'Face local point is not finite.'
      end

      # Project onto face.plane before transforming the reference point.
      signed_offset = (dot_product(plane_normal, local_point) + coefficients[3]) / plane_length_squared
      local_plane_point = 3.times.map do |axis|
        local_point[axis] - plane_normal[axis] * signed_offset
      end
      local_normal = face.normal
      vector = [local_normal.x.to_f, local_normal.y.to_f, local_normal.z.to_f]
      raise ArgumentError, 'Face local normal is invalid.' unless vector.all?(&:finite?)

      if transformation
        matrix = Array(transformation.to_a).map { |value| Float(value) }
        unless matrix.length == 16 && matrix.all?(&:finite?)
          raise ArgumentError, 'Face transformation is invalid.'
        end
        # SketchUp stores X,Y,Z basis vectors in columns at 0,4,8.
        x_axis = [matrix[0], matrix[1], matrix[2]]
        y_axis = [matrix[4], matrix[5], matrix[6]]
        z_axis = [matrix[8], matrix[9], matrix[10]]
        x_cofactor = cross_product(y_axis, z_axis)
        y_cofactor = cross_product(z_axis, x_axis)
        z_cofactor = cross_product(x_axis, y_axis)
        determinant = dot_product(x_axis, x_cofactor)
        maximum = (x_axis + y_axis + z_axis).map(&:abs).max
        unless determinant.finite? && maximum.positive? &&
               determinant.abs > SINGULAR_RELATIVE_EPSILON * maximum**3
          raise ArgumentError, 'Face transformation is singular or near-singular.'
        end

        # (M^-1)^T n = cofactors(M) * n / det(M).
        # Keep the determinant sign even after normalization (reflection).
        sign = determinant.negative? ? -1.0 : 1.0
        vector = 3.times.map do |axis|
          sign * (x_cofactor[axis] * vector[0] +
                  y_cofactor[axis] * vector[1] +
                  z_cofactor[axis] * vector[2])
        end
        local_plane_point = 3.times.map do |axis|
          matrix[12 + axis] + x_axis[axis] * local_plane_point[0] +
            y_axis[axis] * local_plane_point[1] + z_axis[axis] * local_plane_point[2]
        end
      end

      maximum_component = vector.map(&:abs).max
      unless maximum_component.finite? && maximum_component.positive? &&
             local_plane_point.all?(&:finite?)
        raise ArgumentError, 'Face world plane is invalid.'
      end
      scaled_vector = vector.map { |value| value / maximum_component }
      length = Math.sqrt(dot_product(scaled_vector, scaled_vector))
      { normal: scaled_vector.map { |value| value / length }, point: local_plane_point }
    end

    def cross_product(first, second)
      [
        (first[1] * second[2]) - (first[2] * second[1]),
        (first[2] * second[0]) - (first[0] * second[2]),
        (first[0] * second[1]) - (first[1] * second[0])
      ]
    end
    private_class_method :cross_product

    def dot_product(first, second)
      (first[0] * second[0]) + (first[1] * second[1]) + (first[2] * second[2])
    end
    private_class_method :dot_product
  end
end
