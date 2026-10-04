# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  module EdgeNativeBridge
    NATIVE_EXTENSION_PATH = File.expand_path(
      File.join(__dir__, '..', 'native', 'edge', 'seoulspace_verify_edge_native.so')
    ).freeze
    NO_MATERIAL = (1 << 64) - 1
    NO_FACE = (1 << 64) - 1
    GEOMETRY_TOLERANCE = 1.0e-9

    module_function

    def available?
      return true if native_loaded?
      return false if @load_failed

      native
      true
    rescue LoadError, StandardError => error
      @load_error = error
      @load_failed = true
      false
    end

    def load_error
      @load_error
    end

    def load_batch(contexts)
      snapshot_started = monotonic_time
      buffer, geometry_count = batch(contexts)
      snapshot_elapsed = monotonic_time - snapshot_started
      load_started = monotonic_time
      loaded_count = native.load_batch(buffer)
      @last_timings = {
        ruby_snapshot: snapshot_elapsed,
        load_batch: monotonic_time - load_started,
        geometry_count: geometry_count,
        buffer_bytes: buffer.bytesize
      }
      loaded_count
    end

    def start_check
      native.start_check
    end

    def get_progress
      native.get_progress
    end

    def get_results
      native.get_results
    end

    def get_edge_ids(type)
      native.get_edge_ids(type.to_s)
    end

    def clear_session
      return false unless native_loaded?

      native.clear_session
    end

    def last_timings
      (@last_timings || {}).dup
    end

    def geometry_key(context)
      Array(context.fetch(:geometry_key)).map(&:to_s).join("\0")
    end

    def batch(contexts)
      grouped = Array(contexts).group_by { |context| geometry_key(context) }
      records = grouped.map { |key, occurrences| geometry_record(key, occurrences) }
      [[records.length].pack('Q<') + records.join, records.length]
    end

    def native
      require NATIVE_EXTENSION_PATH unless native_loaded?
      SeoulSpaceVerify::EdgeNative
    end

    def native_loaded?
      defined?(SeoulSpaceVerify::EdgeNative) && SeoulSpaceVerify::EdgeNative.respond_to?(:load_batch)
    end

    def geometry_record(key, occurrences)
      entities = occurrences.first.fetch(:entities).to_a
      faces = entities.select { |entity| entity_type(entity) == 'Face' && valid_entity?(entity) }
      edges = entities.select { |entity| entity_type(entity) == 'Edge' && valid_entity?(entity) }
      material_ids = {}.compare_by_identity
      materials = []
      material_id = lambda do |material|
        next NO_MATERIAL unless material

        material_ids.fetch(material) do
          id = materials.length
          material_ids[material] = id
          materials << material
          id
        end
      end
      direct_material_ids = faces.map { |face| material_id.call(face.material) }
      placement_material_ids = occurrences.map { |context| material_id.call(context[:effective_material]) }
      face_indices = {}.compare_by_identity
      faces.each_with_index { |face, index| face_indices[face] = index }

      material_buffer = materials.each_with_index.map do |material, id|
        [id, textured_material?(material) ? 1 : 0].pack('Q<2')
      end.join
      face_buffer = faces.each_with_index.map do |face, index|
        plane = Array(face.plane).map(&:to_f)
        raise 'Edge Native face plane must contain four values.' unless plane.length == 4

        [direct_material_ids[index]].pack('Q<') + plane.pack('E4')
      end.join
      placement_buffer = placement_material_ids.pack('Q<*')
      edge_buffer = edges.map do |edge|
        pack_edge(edge, faces, face_indices, direct_material_ids, placement_material_ids, materials)
      end.join
      binary_key = key.to_s.b
      padding = "\0".b * ((8 - (binary_key.bytesize % 8)) % 8)
      body = binary_key + padding + material_buffer + face_buffer + edge_buffer + placement_buffer
      [48 + body.bytesize, binary_key.bytesize, materials.length, faces.length, edges.length,
       occurrences.length].pack('Q<6') + body
    end
    private_class_method :geometry_record

    def pack_edge(edge, faces, face_indices, direct_material_ids, placement_material_ids, materials)
      adjacent = Array(edge.faces)
      first_index = adjacent.length == 2 ? face_indices.fetch(adjacent[0], NO_FACE) : NO_FACE
      second_index = adjacent.length == 2 ? face_indices.fetch(adjacent[1], NO_FACE) : NO_FACE
      uv = Array.new(12, 0.0)
      uv_valid = false
      if adjacent.length == 2 && first_index != NO_FACE && second_index != NO_FACE &&
         textured_comparison_required?(
           first_index,
           second_index,
           direct_material_ids,
           placement_material_ids,
           materials
         )
        uv_values = uv_snapshot(faces[first_index], faces[second_index])
        if uv_values
          uv = uv_values
          uv_valid = true
        end
      end
      header = [
        Integer(edge.persistent_id),
        adjacent.length,
        first_index,
        second_index,
        edge.soft? ? 1 : 0,
        uv_valid ? 1 : 0
      ].pack('Q<6')
      header + uv.pack('E12')
    end
    private_class_method :pack_edge

    def textured_comparison_required?(
      first_index,
      second_index,
      direct_material_ids,
      placement_material_ids,
      materials
    )
      placement_material_ids.any? do |inherited_id|
        first_id = direct_material_ids[first_index] == NO_MATERIAL ? inherited_id : direct_material_ids[first_index]
        second_id = direct_material_ids[second_index] == NO_MATERIAL ? inherited_id : direct_material_ids[second_index]
        first_id == second_id && first_id != NO_MATERIAL && textured_material?(materials[first_id])
      end
    end
    private_class_method :textured_comparison_required?

    def uv_snapshot(first_face, second_face)
      points = uv_sample_points(first_face)
      first_uvs = normalized_uvs(first_face, points)
      second_uvs = normalized_uvs(second_face, points)
      return nil if first_uvs.any?(&:nil?) || second_uvs.any?(&:nil?)

      first_uvs.flatten + second_uvs.flatten
    rescue StandardError
      nil
    end
    private_class_method :uv_snapshot

    def uv_sample_points(face)
      points = Array(face.outer_loop&.vertices).map(&:position)
      raise ArgumentError, 'Texture Mapping sample has fewer than three points.' if points.length < 3

      points.each_with_index do |origin, first_index|
        ((first_index + 1)...points.length).each do |second_index|
          ((second_index + 1)...points.length).each do |third_index|
            sample = [origin, points[second_index], points[third_index]]
            return sample unless collinear_points?(*sample)
          end
        end
      end
      raise ArgumentError, 'Texture Mapping sample points are collinear.'
    end
    private_class_method :uv_sample_points

    def collinear_points?(first, second, third)
      first_vector = 3.times.map { |axis| coordinate(second, axis) - coordinate(first, axis) }
      second_vector = 3.times.map { |axis| coordinate(third, axis) - coordinate(first, axis) }
      cross = [
        (first_vector[1] * second_vector[2]) - (first_vector[2] * second_vector[1]),
        (first_vector[2] * second_vector[0]) - (first_vector[0] * second_vector[2]),
        (first_vector[0] * second_vector[1]) - (first_vector[1] * second_vector[0])
      ]
      Math.sqrt(cross.sum { |value| value * value }) <= GEOMETRY_TOLERANCE
    end
    private_class_method :collinear_points?

    def coordinate(point, axis)
      [point.x.to_f, point.y.to_f, point.z.to_f][axis]
    end
    private_class_method :coordinate

    def normalized_uvs(face, points)
      writer = texture_writer
      helper = writer ? face.get_UVHelper(true, false, writer) : face.get_UVHelper(true, false)
      points.map do |point|
        uvq = helper.get_front_UVQ(point)
        q = uvq.z.to_f
        next nil if q.abs <= GEOMETRY_TOLERANCE

        [uvq.x.to_f / q, uvq.y.to_f / q]
      end
    end
    private_class_method :normalized_uvs

    def texture_writer
      return @texture_writer if @texture_writer
      return nil unless defined?(Sketchup) && Sketchup.respond_to?(:create_texture_writer)

      @texture_writer = Sketchup.create_texture_writer
    rescue StandardError
      nil
    end
    private_class_method :texture_writer

    def textured_material?(material)
      material && material.respond_to?(:texture) && !material.texture.nil?
    end
    private_class_method :textured_material?

    def entity_type(entity)
      return entity.typename.to_s if entity.respond_to?(:typename)

      entity.class.name.to_s.split('::').last
    end
    private_class_method :entity_type

    def valid_entity?(entity)
      !entity.respond_to?(:valid?) || entity.valid?
    end
    private_class_method :valid_entity?

    def monotonic_time
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
    private_class_method :monotonic_time
  end
end
