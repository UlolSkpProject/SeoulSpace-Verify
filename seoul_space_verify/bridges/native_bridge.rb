# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  module NativeBridge
    NATIVE_EXTENSION_PATH = File.expand_path(File.join(__dir__, '..', 'native', 'overlap', 'solid_overlap_inspector.so')).freeze
    CHECK_METHODS = {
      'modeling' => :check_modeling_overlap,
      'rm' => :check_rm_overlap,
      'modeling_rm' => :check_modeling_rm_overlap
    }.freeze

    module_function

    def load_modeling_batch(contexts)
      native.load_modeling_batch(solid_batch(contexts))
    end

    def load_rm_batch(contexts)
      native.load_rm_batch(solid_batch(contexts))
    end

    def start_check(type, thin_threshold_inches, direct_overlap_threshold_inches)
      thin_threshold = Float(thin_threshold_inches)
      direct_overlap_threshold = Float(direct_overlap_threshold_inches)
      unless thin_threshold.finite? && thin_threshold.positive?
        raise ArgumentError, 'Overlap thin threshold must be finite and positive.'
      end
      unless direct_overlap_threshold.finite? && direct_overlap_threshold > thin_threshold
        raise ArgumentError, 'Direct overlap threshold must be finite and greater than the thin threshold.'
      end

      native.public_send(
        CHECK_METHODS.fetch(type.to_s),
        thin_threshold,
        direct_overlap_threshold
      )
    end

    def get_progress
      native.get_progress
    end

    def release_solid_pools
      native.release_solid_pools
    end

    def get_overlap(type, pair_key)
      native.get_overlap(type.to_s, pair_key.to_s)
    end

    def clear_session
      return false unless native_loaded?

      native.clear_session
    end

    def solid_batch(contexts)
      records = Array(contexts).map { |context| solid_record(context) }
      [records.length].pack('Q<') + records.join
    end

    def pair_key(paths)
      Array(paths).map(&:to_s).sort.join(':')
    end

    def overlay_geometry(vertex_buffer, triangle_buffer)
      coordinates = vertex_buffer.unpack('E*')
      indices = triangle_buffer.unpack('Q<*')
      raise 'Native overlap vertex buffer is invalid.' unless (coordinates.length % 3).zero?
      raise 'Native overlap triangle buffer is invalid.' unless (indices.length % 3).zero?

      points = coordinates.each_slice(3).map { |x, y, z| Geom::Point3d.new(x, y, z) }
      triangles = indices.map { |index| points.fetch(index) }
      raise 'Native overlap geometry has no triangles.' if triangles.empty?

      { triangles: triangles, lines: [], bounds: point_bounds(points) }
    end

    def native
      require NATIVE_EXTENSION_PATH unless native_loaded?
      SeoulSpaceVerify::Native
    end

    def native_loaded?
      defined?(SeoulSpaceVerify::Native) && SeoulSpaceVerify::Native.respond_to?(:load_modeling_batch)
    end

    def solid_record(context)
      key = context.fetch(:persistent_id_path).to_s.b
      vertices, triangles = mesh_buffers(context)
      transform = context.fetch(:transformation).to_a.map(&:to_f)
      raise 'Solid transform must contain exactly 16 values.' unless transform.length == 16

      padding = "\0".b * ((8 - (key.bytesize % 8)) % 8)
      body = key + padding + transform.pack('E*') + vertices.pack('E*') + triangles.pack('Q<*')
      record_size = 32 + body.bytesize
      [record_size, key.bytesize, vertices.length / 3, triangles.length / 3].pack('Q<4') + body
    end
    private_class_method :solid_record

    def mesh_buffers(context)
      vertices = []
      triangles = []
      vertex_indices = {}
      source_entities(context).grep(Sketchup::Face).each do |face|
        mesh = face.mesh(0)
        local_to_global = Array.new(mesh.count_points + 1)
        mesh.points.each_with_index do |point, zero_based_index|
          coordinates = [point.x.to_f, point.y.to_f, point.z.to_f]
          packed = coordinates.pack('E3')
          global_index = vertex_indices[packed]
          unless global_index
            global_index = vertices.length / 3
            vertex_indices[packed] = global_index
            vertices.concat(coordinates)
          end
          local_to_global[zero_based_index + 1] = global_index
        end
        mesh.polygons.each do |polygon|
          raise "Face mesh returned a non-triangle polygon (#{polygon.length} vertices)." unless polygon.length == 3

          triangles.concat(polygon.map { |encoded_index| local_to_global.fetch(encoded_index.abs) })
        end
      end
      raise 'Solid has no Face/Triangle geometry.' if triangles.empty?

      [vertices, triangles]
    end
    private_class_method :mesh_buffers

    def source_entities(context)
      entities = context[:entities]
      return entities.to_a if entities.respond_to?(:to_a)

      group = context.fetch(:group)
      definition = group.definition if group.respond_to?(:definition)
      source = definition&.respond_to?(:entities) ? definition.entities : group.entities
      source.to_a
    end
    private_class_method :source_entities

    def point_bounds(points)
      raise 'Native overlap geometry has no vertices.' if points.empty?

      coordinates = points.map { |point| [point.x.to_f, point.y.to_f, point.z.to_f] }
      {
        min: 3.times.map { |axis| coordinates.map { |row| row[axis] }.min },
        max: 3.times.map { |axis| coordinates.map { |row| row[axis] }.max }
      }
    end
    private_class_method :point_bounds
  end
end
