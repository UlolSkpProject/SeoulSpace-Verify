# frozen_string_literal: true

module SeoulSpaceVerify
  class ModelingEdgeInspector
    GEOMETRY_TOLERANCE = 1.0e-9
    UV_TOLERANCE = 1.0e-5

    def reset
      @texture_writer = nil
    end

    def classification(edge, inherited_material)
      faces = coplanar_faces(edge)
      return nil unless faces

      first_material = effective_material(faces[0], inherited_material)
      second_material = effective_material(faces[1], inherited_material)
      equivalent_mapping = same_material?(first_material, second_material) &&
        equivalent_texture_mapping?(faces[0], faces[1], first_material)

      return :unnecessary_edge if equivalent_mapping
      return :soft_edge if soft_edge?(edge)

      nil
    rescue StandardError
      nil
    end

    def equivalent_texture_mapping?(first_face, second_face, material)
      return true unless textured_material?(material)

      sample_points = uv_sample_points(first_face)
      first_uvs = sample_points.map { |point| normalized_front_uv(first_face, point) }
      second_uvs = sample_points.map { |point| normalized_front_uv(second_face, point) }
      return false if first_uvs.any?(&:nil?) || second_uvs.any?(&:nil?)

      offset = subtract_uv(second_uvs.first, first_uvs.first)
      return false unless integer_tile_offset?(offset)

      (1...sample_points.length).all? do |index|
        first_delta = subtract_uv(first_uvs[index], first_uvs.first)
        second_delta = subtract_uv(second_uvs[index], second_uvs.first)
        equivalent_uv?(first_delta, second_delta)
      end
    rescue StandardError
      false
    end

    private

    def coplanar_faces(edge)
      return nil unless edge.respond_to?(:faces)

      faces = edge.faces.to_a
      return nil unless faces.length == 2
      return faces if face_coplanar?(faces[0], faces[1])

      nil
    end

    def face_coplanar?(first, second)
      return first.coplanar_with?(second) if first.respond_to?(:coplanar_with?)
      return false unless first.respond_to?(:normal) && second.respond_to?(:normal)

      first_normal = first.normal
      second_normal = second.normal
      first_normal && second_normal && first_normal.respond_to?(:parallel?) &&
        first_normal.parallel?(second_normal)
    rescue StandardError
      false
    end

    def effective_material(face, inherited_material)
      face_material = face.material if face.respond_to?(:material)
      face_material || inherited_material
    end

    def same_material?(first, second)
      first.equal?(second) || first == second
    end

    def textured_material?(material)
      material && material.respond_to?(:texture) && !material.texture.nil?
    end

    def soft_edge?(edge)
      edge.respond_to?(:soft?) && edge.soft?
    end

    def uv_sample_points(face)
      loop = face.outer_loop if face.respond_to?(:outer_loop)
      points = Array(loop&.vertices).map(&:position)
      raise ArgumentError, 'Texture Mapping 표본점이 부족합니다.' if points.length < 3

      points.each_with_index do |origin, first_index|
        ((first_index + 1)...points.length).each do |second_index|
          ((second_index + 1)...points.length).each do |third_index|
            sample = [origin, points[second_index], points[third_index]]
            return sample unless collinear_points?(*sample)
          end
        end
      end
      raise ArgumentError, 'Texture Mapping 표본점이 일직선입니다.'
    end

    def collinear_points?(first, second, third)
      first_vector = subtract_point(second, first)
      second_vector = subtract_point(third, first)
      cross = [
        (first_vector[1] * second_vector[2]) - (first_vector[2] * second_vector[1]),
        (first_vector[2] * second_vector[0]) - (first_vector[0] * second_vector[2]),
        (first_vector[0] * second_vector[1]) - (first_vector[1] * second_vector[0])
      ]
      Math.sqrt(cross.sum { |value| value * value }) <= GEOMETRY_TOLERANCE
    end

    def subtract_point(first, second)
      first_coordinates = point_coordinates(first)
      second_coordinates = point_coordinates(second)
      3.times.map { |axis| first_coordinates[axis] - second_coordinates[axis] }
    end

    def point_coordinates(point)
      [point.x.to_f, point.y.to_f, point.z.to_f]
    end

    def normalized_front_uv(face, point)
      helper = uv_helper(face)
      uvq = helper.get_front_UVQ(point)
      q = uvq.z.to_f
      return nil if q.abs <= GEOMETRY_TOLERANCE

      [uvq.x.to_f / q, uvq.y.to_f / q]
    end

    def uv_helper(face)
      writer = texture_writer
      return face.get_UVHelper(true, false, writer) if writer

      face.get_UVHelper(true, false)
    end

    def texture_writer
      return @texture_writer if defined?(@texture_writer) && @texture_writer
      return nil unless defined?(Sketchup) && Sketchup.respond_to?(:create_texture_writer)

      @texture_writer = Sketchup.create_texture_writer
    rescue StandardError
      nil
    end

    def subtract_uv(first, second)
      [first[0] - second[0], first[1] - second[1]]
    end

    def integer_tile_offset?(offset)
      offset.all? { |value| (value - value.round).abs <= UV_TOLERANCE }
    end

    def equivalent_uv?(first, second)
      (first[0] - second[0]).abs <= UV_TOLERANCE &&
        (first[1] - second[1]).abs <= UV_TOLERANCE
    end
  end
end
