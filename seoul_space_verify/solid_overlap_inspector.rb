# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  # Uses transformed bounding boxes as a broad phase and SketchUp's solid
  # boolean intersection on disposable instances as the exact phase.
  class SolidOverlapInspector
    LINEAR_TOLERANCE_INCHES = 1.0e-7
    VOLUME_TOLERANCE_IN3 = 1.0e-9

    def initialize(model_provider = nil)
      @model_provider = model_provider || -> { Sketchup.active_model }
    end

    def candidate_pairs(contexts)
      solids = Array(contexts).select { |context| context[:leaf] && context[:solid] }
      bounded = solids.filter_map do |context|
        bounds = transformed_bounds(context)
        [context, bounds] if bounds
      end

      active = []
      pairs = []
      bounded.sort_by { |_context, bounds| bounds[:min][0] }.each do |current|
        current_min_x = current[1][:min][0]
        active.reject! do |_context, bounds|
          bounds[:max][0] - current_min_x <= LINEAR_TOLERANCE_INCHES
        end
        active.each do |candidate|
          if bounds_overlap_with_volume?(candidate[1], current[1])
            pairs << [candidate[0], current[0]]
          end
        end
        active << current
      end
      pairs
    rescue StandardError
      []
    end

    def inspect_pair(first, second, target_entities, overlay_parent_transformation = nil)
      model = @model_provider.call
      return failure('SketchUp 모델을 찾을 수 없습니다.') unless model
      return failure('임시 Solid를 생성할 Entities를 찾을 수 없습니다.') unless target_entities

      operation_started = false
      temporary_entities = []
      started = model.start_operation('Check Modeling Solid Overlap', true)
      return failure('임시 Solid 검사 작업을 시작할 수 없습니다.') unless started

      operation_started = true

      first_copy = build_boolean_copy(first, target_entities)
      second_copy = build_boolean_copy(second, target_entities)
      temporary_entities.concat([first_copy, second_copy].compact)
      return failure('Solid 검사 복사본을 만들 수 없습니다.') unless first_copy && second_copy
      return failure('Solid Boolean 교차 기능을 사용할 수 없습니다.') unless first_copy.respond_to?(:intersect)

      result = first_copy.intersect(second_copy)
      temporary_entities << result if result
      volume = solid_volume(result)
      geometry = if volume > VOLUME_TOLERANCE_IN3
                   overlay_geometry(result, overlay_parent_transformation)
                 end
      {
        ok: true,
        overlap: volume > VOLUME_TOLERANCE_IN3,
        volume_in3: volume,
        volume_mm3: volume * (25.4**3),
        overlay_geometry: geometry
      }
    rescue StandardError => e
      failure("#{e.class}: #{e.message}")
    ensure
      if operation_started
        begin
          aborted = model.abort_operation
          erase_temporary_entities(temporary_entities) if aborted == false
        rescue StandardError
          erase_temporary_entities(temporary_entities)
        end
      end
    end

    private

    def transformed_bounds(context)
      group = context[:group]
      return nil unless group.respond_to?(:definition)

      definition = group.definition
      return nil unless definition&.respond_to?(:bounds)

      bounds = definition.bounds
      return nil unless bounds&.respond_to?(:corner)

      points = 8.times.map do |index|
        transform_point(bounds.corner(index), context[:transformation])
      end
      coordinates = points.map { |point| [point.x.to_f, point.y.to_f, point.z.to_f] }
      {
        min: 3.times.map { |axis| coordinates.map { |row| row[axis] }.min },
        max: 3.times.map { |axis| coordinates.map { |row| row[axis] }.max }
      }
    end

    def transform_point(point, transformation)
      return point unless transformation
      return point.transform(transformation) if point.respond_to?(:transform)

      transformation * point
    end

    def bounds_overlap_with_volume?(first, second)
      3.times.all? do |axis|
        overlap = [first[:max][axis], second[:max][axis]].min -
                  [first[:min][axis], second[:min][axis]].max
        overlap > LINEAR_TOLERANCE_INCHES
      end
    end

    def build_boolean_copy(context, target_entities)
      group = context[:group]
      return nil unless group.respond_to?(:definition)
      return nil unless target_entities.respond_to?(:add_instance)

      copy = target_entities.add_instance(group.definition, context[:transformation])
      copy.make_unique if copy&.respond_to?(:make_unique)
      copy
    end

    def solid_volume(entity)
      return 0.0 unless entity&.respond_to?(:volume)
      return 0.0 unless manifold?(entity)

      volume = entity.volume.to_f
      volume.positive? ? volume : 0.0
    rescue StandardError
      0.0
    end

    def manifold?(entity)
      definition = entity.definition if entity.respond_to?(:definition)
      return definition.manifold? if definition&.respond_to?(:manifold?)
      return entity.manifold? if entity.respond_to?(:manifold?)

      false
    rescue StandardError
      false
    end

    def overlay_geometry(entity, parent_transformation = nil)
      definition = entity.definition if entity.respond_to?(:definition)
      entities = definition.entities if definition&.respond_to?(:entities)
      return nil unless entities

      transformation = entity.transformation if entity.respond_to?(:transformation)
      transformation = compose_transformation(parent_transformation, transformation)
      triangles = []
      lines = []

      entities.each do |child|
        case child.typename.to_s
        when 'Face'
          append_face_triangles(triangles, child, transformation)
        when 'Edge'
          append_edge_line(lines, child, transformation)
        end
      end

      points = triangles + lines
      return nil if triangles.empty? || points.empty?

      {
        triangles: triangles,
        lines: lines,
        bounds: point_bounds(points)
      }
    rescue StandardError
      nil
    end

    def append_face_triangles(target, face, transformation)
      mesh = face.mesh(0)
      1.upto(mesh.count_polygons) do |index|
        polygon = Array(mesh.polygon_points_at(index)).map do |point|
          transform_point(point, transformation)
        end
        next if polygon.length < 3

        1.upto(polygon.length - 2) do |offset|
          target.concat([polygon[0], polygon[offset], polygon[offset + 1]])
        end
      end
    end

    def append_edge_line(target, edge, transformation)
      return unless edge.respond_to?(:start) && edge.respond_to?(:end)

      target << transform_point(edge.start.position, transformation)
      target << transform_point(edge.end.position, transformation)
    end

    def point_bounds(points)
      coordinates = points.map { |point| [point.x.to_f, point.y.to_f, point.z.to_f] }
      {
        min: 3.times.map { |axis| coordinates.map { |row| row[axis] }.min },
        max: 3.times.map { |axis| coordinates.map { |row| row[axis] }.max }
      }
    end

    def compose_transformation(parent, child)
      return child unless parent
      return parent unless child

      parent * child
    rescue StandardError
      child || parent
    end

    def erase_temporary_entities(entities)
      Array(entities).compact.uniq.each do |entity|
        next if entity.respond_to?(:valid?) && !entity.valid?

        entity.erase! if entity.respond_to?(:erase!)
      rescue StandardError
        nil
      end
    end

    def failure(message)
      {
        ok: false,
        overlap: false,
        volume_in3: 0.0,
        volume_mm3: 0.0,
        message: message
      }
    end
  end
end
