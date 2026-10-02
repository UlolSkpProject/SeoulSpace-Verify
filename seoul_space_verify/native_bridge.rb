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

      unless selection.length == 2
        puts 'Solid Group 또는 Component를 두 개 선택하세요.'
        return
      end

      unless selection.all? { |entity| solid?(entity) }
        puts '선택한 Entity 중 Solid가 아닌 항목이 있습니다.'
        return
      end

      first_payload = native_payload(selection[0], model)
      second_payload = native_payload(selection[1], model)

      require NATIVE_EXTENSION_PATH

      volume_m3, vertex_buffer, triangle_buffer =
        SeoulSpaceVerify::Native.intersect_geometry(
          *first_payload,
          *second_payload
        )

      if volume_m3 <= 0.0 || vertex_buffer.empty? || triangle_buffer.empty?
        overlay_service.clear
        puts format(
          '[Native] Solid IDs=%d, %d, Intersection Volume=0.000000000 m³',
          first_payload[0],
          second_payload[0]
        )
        return
      end

      geometry = overlay_geometry(vertex_buffer, triangle_buffer)
      result = overlay_service.show(model, geometry)

      unless result[:ok]
        raise result[:message] || '3D Overlay 표시 실패'
      end

      puts format(
        '[Native] Solid IDs=%d, %d, Intersection Volume=%.9f m³',
        first_payload[0],
        second_payload[0],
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
          # Ruby 3.2 Array#pack specifier
          # E3  : little-endian double 3개
          # E*  : little-endian double n개
          # Q<* : little-endian uint64 n개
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
        entity.persistent_id,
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

    def overlay_geometry(vertex_buffer, triangle_buffer)
      coordinates = vertex_buffer.unpack('E*')
      indices = triangle_buffer.unpack('Q<*')

      unless coordinates.length % 3 == 0
        raise 'Native intersection vertex buffer is invalid.'
      end

      unless indices.length % 3 == 0
        raise 'Native intersection triangle buffer is invalid.'
      end

      points = coordinates.each_slice(3).map do |x, y, z|
        Geom::Point3d.new(x, y, z)
      end

      triangles = indices.map do |index|
        points.fetch(index)
      end

      {
        triangles: triangles,
        lines: [],
        bounds: point_bounds(points)
      }
    end

    def point_bounds(points)
      raise 'Native intersection geometry has no vertices.' if points.empty?

      {
        min: [
          points.map { |point| point.x.to_f }.min,
          points.map { |point| point.y.to_f }.min,
          points.map { |point| point.z.to_f }.min
        ],
        max: [
          points.map { |point| point.x.to_f }.max,
          points.map { |point| point.y.to_f }.max,
          points.map { |point| point.z.to_f }.max
        ]
      }
    end

    def overlay_service
      @overlay_service ||= SeoulSpaceVerify::OverlapOverlayService.new
    end
  end
end
