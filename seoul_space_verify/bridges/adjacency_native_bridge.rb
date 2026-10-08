# frozen_string_literal: true
# encoding: UTF-8

require_relative '../services/world_face_geometry'

module SeoulSpaceVerify
  module AdjacencyNativeBridge
    NATIVE_EXTENSION_PATH = File.expand_path(
      File.join(__dir__, '..', 'native', 'adjacency', 'rm_door_adjacency_inspector.so')
    ).freeze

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

    def load_batch(entries)
      native.load_batch(batch(entries))
    end

    def start_check(length_tolerance, normal_tolerance)
      native.start_check(length_tolerance.to_f, normal_tolerance.to_f)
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

    def batch(entries)
      records = Array(entries).map { |entry| solid_record(entry) }
      [records.length].pack('Q<') + records.join
    end

    def native
      require NATIVE_EXTENSION_PATH unless native_loaded?
      SeoulSpaceVerify::AdjacencyNative
    end

    def native_loaded?
      defined?(SeoulSpaceVerify::AdjacencyNative) && SeoulSpaceVerify::AdjacencyNative.respond_to?(:load_batch)
    end

    def solid_record(entry)
      context = entry.fetch(:context)
      key = context.fetch(:persistent_id_path).to_s.b
      role = entry.fetch(:kind) == :door ? 0 : 1
      faces = source_entities(context).select { |entity| entity_type(entity) == 'Face' }.map do |face|
        face_record(face, context[:transformation])
      end
      raise "Adjacency solid #{key} has no Face geometry." if faces.empty?

      padding = "\0".b * ((8 - (key.bytesize % 8)) % 8)
      body = key + padding + faces.join
      [32 + body.bytesize, key.bytesize, role, faces.length].pack('Q<4') + body
    end
    private_class_method :solid_record

    def face_record(face, transformation)
      outer_points = face.outer_loop.vertices.map do |vertex|
        point_coordinates(transform_point(vertex.position, transformation))
      end
      raise 'Adjacency Face outer loop must contain at least three points.' if outer_points.length < 3

      reference_normal = transformed_normal_reference(face, transformation)
      normal = WorldFaceGeometry.normal(outer_points, reference_normal: reference_normal)
      raise 'Adjacency Face must have a valid world-space normal.' unless normal

      triangles = face_triangles(face, transformation)
      body = normal.pack('E3') +
             outer_points.flatten.pack('E*') + triangles.flatten.pack('E*')
      persistent_id = face.respond_to?(:persistent_id) ? face.persistent_id : face.entityID
      [56 + outer_points.length * 24 + triangles.length * 72,
       persistent_id.to_i, outer_points.length, triangles.length].pack('Q<4') + body
    end
    private_class_method :face_record

    def transformed_normal_reference(face, transformation)
      normal = face.normal
      normal = normal.transform(transformation) if transformation
      [normal.x.to_f, normal.y.to_f, normal.z.to_f]
    rescue StandardError
      nil
    end
    private_class_method :transformed_normal_reference

    def face_triangles(face, transformation)
      mesh = face.mesh
      points = (1..mesh.count_points).map do |index|
        point_coordinates(transform_point(mesh.point_at(index), transformation))
      end
      (1..mesh.count_polygons).flat_map do |index|
        polygon = mesh.polygon_at(index).map { |point_index| points.fetch(point_index.abs - 1) }
        next [] if polygon.length < 3

        polygon.length == 3 ? [polygon] : (1...(polygon.length - 1)).map do |offset|
          [polygon.first, polygon[offset], polygon[offset + 1]]
        end
      end
    end
    private_class_method :face_triangles

    def transform_point(point, transformation)
      return point unless transformation
      return point.transform(transformation) if point.respond_to?(:transform)

      transformation * point
    end
    private_class_method :transform_point

    def point_coordinates(point)
      [point.x.to_f, point.y.to_f, point.z.to_f]
    end
    private_class_method :point_coordinates

    def source_entities(context)
      group = context.fetch(:group)
      definition = group.definition if group.respond_to?(:definition)
      source = definition&.respond_to?(:entities) ? definition.entities : group.entities
      source.to_a
    end
    private_class_method :source_entities

    def entity_type(entity)
      return entity.typename.to_s if entity.respond_to?(:typename)

      entity.class.name.to_s.split('::').last
    end
    private_class_method :entity_type
  end
end
