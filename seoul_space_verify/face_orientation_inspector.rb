# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  # Finds faces whose current winding must be reversed for a closed shell to
  # have consistent, outward-facing normals. This class never mutates geometry.
  class FaceOrientationInspector
    VOLUME_EPSILON = 1.0e-9
    RAY_EPSILON = 1.0e-9
    RAY_DIRECTIONS = [
      [1.0, 0.371, 0.529],
      [0.419, 1.0, 0.613],
      [0.557, 0.293, 1.0]
    ].freeze

    def reversed_faces(group)
      @triangle_cache = {}
      faces = group_faces(group)
      return [] if faces.empty?
      return [] unless faces.all? { |face| orientation_geometry_available?(face) }

      components = face_components(faces)
      components.flat_map do |component|
        signs = propagated_orientation_signs(component)
        next [] unless signs.length == component.length

        volume = shell_signed_volume(component, signs)
        next [] if volume.abs <= VOLUME_EPSILON

        depth = components.count do |candidate|
          candidate != component && shell_contains_point?(candidate, representative_point(component))
        end
        wants_positive_volume = depth.even?
        reverse_all = wants_positive_volume ? volume.negative? : volume.positive?

        component.select do |face|
          sign = signs.fetch(face)
          reverse_all ? sign == 1 : sign == -1
        end
      end
    rescue StandardError
      []
    end

    private

    def group_faces(group)
      entities = group.entities if group.respond_to?(:entities)
      if !entities && group.respond_to?(:definition) && group.definition.respond_to?(:entities)
        entities = group.definition.entities
      end
      return [] unless entities

      entities.to_a.select { |entity| entity_type(entity) == 'Face' && valid_entity?(entity) }
    end

    def orientation_geometry_available?(face)
      face.respond_to?(:edges) && face.respond_to?(:loops) &&
        face.loops.all? { |loop| loop.respond_to?(:vertices) }
    end

    def face_components(faces)
      face_set = faces.each_with_object({}) { |face, memo| memo[face] = true }
      remaining = face_set.dup
      components = []

      until remaining.empty?
        seed = remaining.keys.first
        component = []
        stack = [seed]
        remaining.delete(seed)

        until stack.empty?
          face = stack.pop
          component << face
          adjacent_faces(face, face_set).each do |neighbor|
            next unless remaining.delete(neighbor)

            stack << neighbor
          end
        end

        components << component
      end

      components
    end

    def adjacent_faces(face, face_set)
      face.edges.flat_map { |edge| edge.respond_to?(:faces) ? edge.faces : [] }
        .uniq
        .select { |candidate| candidate != face && face_set[candidate] && valid_entity?(candidate) }
    end

    def propagated_orientation_signs(faces)
      face_set = faces.each_with_object({}) { |face, memo| memo[face] = true }
      signs = {}

      faces.each do |seed|
        next if signs.key?(seed)

        signs[seed] = 1
        stack = [seed]
        until stack.empty?
          face = stack.pop
          face.edges.each do |edge|
            Array(edge.respond_to?(:faces) ? edge.faces : nil).each do |neighbor|
              next if neighbor == face || !face_set[neighbor] || !valid_entity?(neighbor)

              expected = adjacent_orientation_sign(face, neighbor, edge, signs.fetch(face))
              next if expected.nil?

              if signs.key?(neighbor)
                return {} unless signs.fetch(neighbor) == expected
              else
                signs[neighbor] = expected
                stack << neighbor
              end
            end
          end
        end
      end

      signs
    end

    def adjacent_orientation_sign(face, neighbor, edge, face_sign)
      face_direction = face_edge_direction(face, edge)
      neighbor_direction = face_edge_direction(neighbor, edge)
      return nil if face_direction.nil? || neighbor_direction.nil?

      -face_sign * face_direction * neighbor_direction
    end

    def face_edge_direction(face, edge)
      edge_vertices = edge.vertices
      return nil unless edge_vertices.length == 2

      face.loops.each do |loop|
        vertices = loop.vertices
        vertices.each_index do |index|
          current = vertices[index]
          following = vertices[(index + 1) % vertices.length]
          return 1 if current == edge_vertices[0] && following == edge_vertices[1]
          return -1 if current == edge_vertices[1] && following == edge_vertices[0]
        end
      end

      nil
    end

    def shell_signed_volume(faces, signs)
      faces.sum { |face| signs.fetch(face, 1) * face_signed_volume(face) }
    end

    def face_signed_volume(face)
      face_triangles(face).sum do |triangle|
        signed_tetrahedron_volume(*triangle)
      end
    end

    def face_triangles(face)
      @triangle_cache[face] ||= mesh_triangles(face) || loop_triangles(face)
    end

    def mesh_triangles(face)
      return nil unless face.respond_to?(:mesh)

      mesh = face.mesh
      return nil unless mesh.respond_to?(:polygons) && mesh.respond_to?(:point_at)

      mesh.polygons.flat_map do |polygon|
        points = polygon.map { |index| mesh.point_at(index.abs) }
        triangulate(points)
      end
    rescue StandardError
      nil
    end

    def loop_triangles(face)
      face.loops.flat_map { |loop| triangulate(loop.vertices.map(&:position)) }
    end

    def triangulate(points)
      return [] if points.length < 3

      origin = points.first
      (1...(points.length - 1)).map { |index| [origin, points[index], points[index + 1]] }
    end

    def signed_tetrahedron_volume(point1, point2, point3)
      (
        (point1.x * ((point2.y * point3.z) - (point2.z * point3.y))) -
        (point1.y * ((point2.x * point3.z) - (point2.z * point3.x))) +
        (point1.z * ((point2.x * point3.y) - (point2.y * point3.x)))
      ) / 6.0
    end

    def representative_point(component)
      component.first.loops.first.vertices.first.position
    end

    def shell_contains_point?(faces, point)
      triangles = faces.flat_map { |face| face_triangles(face) }
      votes = RAY_DIRECTIONS.count { |direction| ray_crossing_count(point, direction, triangles).odd? }
      votes >= 2
    end

    def ray_crossing_count(point, direction, triangles)
      distances = triangles.filter_map { |triangle| ray_triangle_distance(point, direction, triangle) }
      distances.sort.each_with_object([]) do |distance, unique|
        unique << distance if unique.empty? || (distance - unique.last).abs > RAY_EPSILON
      end.length
    end

    def ray_triangle_distance(origin, direction, triangle)
      vertex0, vertex1, vertex2 = triangle.map { |point| coordinates(point) }
      ray_origin = coordinates(origin)
      edge1 = subtract(vertex1, vertex0)
      edge2 = subtract(vertex2, vertex0)
      h = cross(direction, edge2)
      determinant = dot(edge1, h)
      return nil if determinant.abs <= RAY_EPSILON

      inverse = 1.0 / determinant
      s = subtract(ray_origin, vertex0)
      u = inverse * dot(s, h)
      return nil if u < -RAY_EPSILON || u > 1.0 + RAY_EPSILON

      q = cross(s, edge1)
      v = inverse * dot(direction, q)
      return nil if v < -RAY_EPSILON || (u + v) > 1.0 + RAY_EPSILON

      distance = inverse * dot(edge2, q)
      distance > RAY_EPSILON ? distance : nil
    end

    def coordinates(point)
      [point.x.to_f, point.y.to_f, point.z.to_f]
    end

    def subtract(left, right)
      [left[0] - right[0], left[1] - right[1], left[2] - right[2]]
    end

    def cross(left, right)
      [
        (left[1] * right[2]) - (left[2] * right[1]),
        (left[2] * right[0]) - (left[0] * right[2]),
        (left[0] * right[1]) - (left[1] * right[0])
      ]
    end

    def dot(left, right)
      (left[0] * right[0]) + (left[1] * right[1]) + (left[2] * right[2])
    end

    def entity_type(entity)
      return entity.typename.to_s if entity.respond_to?(:typename)

      entity.class.name.to_s.split('::').last
    end

    def valid_entity?(entity)
      !entity.respond_to?(:valid?) || entity.valid?
    end
  end
end
