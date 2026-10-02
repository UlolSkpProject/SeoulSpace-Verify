# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  module OrientationNativeBridge
    NATIVE_EXTENSION_PATH = File.expand_path(File.join(__dir__, '..', 'native', 'orientation', 'seoulspace_verify_orientation_native.so')).freeze

    module_function

    def available?
      return true if native_loaded?
      return false if @load_failed

      native
      true
    rescue LoadError, StandardError
      @load_failed = true
      false
    end

    def load_batch(contexts)
      native.load_batch(batch(contexts))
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

    def clear_session
      return false unless native_loaded?

      native.clear_session
    end

    def batch(contexts)
      records = Array(contexts).map { |context| solid_record(context) }
      [records.length].pack('Q<') + records.join
    end

    def native
      require NATIVE_EXTENSION_PATH unless native_loaded?
      SeoulSpaceVerify::OrientationNative
    end

    def native_loaded?
      defined?(SeoulSpaceVerify::OrientationNative) &&
        SeoulSpaceVerify::OrientationNative.respond_to?(:load_batch)
    end

    def solid_record(context)
      key = context.fetch(:persistent_id_path).to_s.b
      topology_indices = {}.compare_by_identity
      topology_vertices = []
      face_records = source_faces(context).map do |face|
        face_record_data(face, topology_indices, topology_vertices)
      end
      topology_buffer = topology_vertices.flatten.pack('E*')
      faces_buffer = face_records.map { |record| pack_face_record(record) }.join
      padding = "\0".b * ((8 - (key.bytesize % 8)) % 8)
      body = key + padding + topology_buffer + faces_buffer
      [32 + body.bytesize, key.bytesize, topology_vertices.length, face_records.length].pack('Q<4') + body
    end
    private_class_method :solid_record

    def face_record_data(face, topology_indices, topology_vertices)
      loops = Array(face.loops).map do |loop|
        Array(loop.vertices).map do |vertex|
          topology_indices.fetch(vertex) do
            index = topology_vertices.length
            topology_indices[vertex] = index
            point = vertex.position
            topology_vertices << [point.x.to_f, point.y.to_f, point.z.to_f]
            index
          end
        end
      end
      {
        persistent_id: Integer(face.persistent_id),
        loops: loops,
        triangles: mesh_triangles(face)
      }
    end
    private_class_method :face_record_data

    def mesh_triangles(face)
      mesh = face.mesh
      Array(mesh.polygons).flat_map do |polygon|
        raise "Face mesh returned a non-triangle polygon (#{polygon.length} vertices)." unless polygon.length == 3

        polygon.map do |encoded_index|
          point = mesh.point_at(encoded_index.abs)
          [point.x.to_f, point.y.to_f, point.z.to_f]
        end
      end
    end
    private_class_method :mesh_triangles

    def pack_face_record(record)
      loops_buffer = record[:loops].map do |indices|
        [indices.length].pack('Q<') + indices.pack('Q<*')
      end.join
      triangle_buffer = record[:triangles].flatten.pack('E*')
      body = loops_buffer + triangle_buffer
      [32 + body.bytesize, record[:persistent_id], record[:loops].length,
       record[:triangles].length / 3].pack('Q<4') + body
    end
    private_class_method :pack_face_record

    def source_faces(context)
      entities = context[:entities]
      unless entities
        group = context.fetch(:group)
        definition = group.definition if group.respond_to?(:definition)
        entities = definition&.respond_to?(:entities) ? definition.entities : group.entities
      end
      entities.to_a.select { |entity| entity_type(entity) == 'Face' && valid_entity?(entity) }
    end
    private_class_method :source_faces

    def entity_type(entity)
      return entity.typename.to_s if entity.respond_to?(:typename)

      entity.class.name.to_s.split('::').last
    end
    private_class_method :entity_type

    def valid_entity?(entity)
      !entity.respond_to?(:valid?) || entity.valid?
    end
    private_class_method :valid_entity?
  end
end
