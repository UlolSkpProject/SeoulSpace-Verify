# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  module NativeBridge
    NATIVE_EXTENSION_PATH = File.join(
      __dir__,
      'native',
      'seoulspace_verify_native.so'
    ).freeze

    module_function

    def call
      model = Sketchup.active_model
      selection = model ? model.selection.to_a : []

      unless selection.length == 1
        puts 'Solid Group 또는 Component를 하나만 선택하세요.'
        return
      end

      solid = selection.first
      unless solid?(solid)
        puts '선택한 Entity는 Solid가 아닙니다.'
        return
      end

      solid_id, vertex_buffer, triangle_buffer, transform_buffer =
        native_payload(solid, model)

      require NATIVE_EXTENSION_PATH
      volume_m3 = SeoulSpaceVerify::Native.solid_volume_m3(
        solid_id,
        vertex_buffer,
        triangle_buffer,
        transform_buffer
      )

      puts format(
        '[Native] Solid ID=%d, Volume=%.9f m³',
        solid_id,
        volume_m3
      )
    rescue LoadError, StandardError => e
      puts "Native 호출 실패: #{e.class}: #{e.message}"
    end

    def solid?(entity)
      return false unless %w[Group ComponentInstance].include?(entity.typename.to_s)

      definition = entity.definition if entity.respond_to?(:definition)
      return definition.manifold? if definition&.respond_to?(:manifold?)

      entity.respond_to?(:manifold?) && entity.manifold?
    rescue StandardError
      false
    end

    def native_payload(entity, model)
      entities = source_entities(entity)
      vertices = []
      triangles = []
      vertex_indices = {}

      entities.grep(Sketchup::Face).each do |face|
        mesh = face.mesh(0)
        local_to_global = Array.new(mesh.count_points + 1)

        mesh.points.each_with_index do |point, zero_based_index|
          coordinates = [
            point.x.to_f,
            point.y.to_f,
            point.z.to_f
          ]
          
          # https://ruby-doc.org/3.2.5/packed_data_rdoc.html
          # ruby3.2 데이터 packing/unpacking specifier
          # E3  : little-endian double 3개
          # E*  : little-endian double n개
          # Q<* : little-endian uint64 n개 (q는 int64, i는 int I는 uint)
          key = coordinates.pack('E3')
          global_index = vertex_indices[key]

          unless global_index
            global_index = vertices.length / 3
            vertex_indices[key] = global_index
            vertices.concat(coordinates)
          end

          local_to_global[zero_based_index + 1] = global_index
        end

        mesh.polygons.each do |polygon|
          unless polygon.length == 3
            raise "Face mesh returned a non-triangle polygon (#{polygon.length} vertices)."
          end

          triangle = polygon.map do |encoded_index|
            local_index = encoded_index.abs
            global_index = local_to_global[local_index]
            raise "Invalid PolygonMesh vertex index: #{encoded_index}" unless global_index

            global_index
          end

          triangles.concat(triangle)
        end
      end

      raise 'Solid에 전달할 Face/Triangle이 없습니다.' if triangles.empty?

      transform = model.edit_transform * entity.transformation

      [
        [entity.persistent_id].pack('Q<'), #명시적 packing
        vertices.pack('E*'),
        triangles.pack('Q<*'),
        transform.to_a.map(&:to_f).pack('E*')
      ]
    end

    def source_entities(entity)
      if entity.respond_to?(:definition) && entity.definition
        entity.definition.entities
      else
        entity.entities
      end
    end
  end
end
