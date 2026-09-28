# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  class BoundingBoxInspector
    LINEAR_TOLERANCE_INCHES = 0.01 / 25.4
    MAX_DETAILS_PER_RULE = 200
    TAG_NAME = 'boundingbox'

    RULE_DEFINITIONS = {
      bounding_box_solid_aabb: {
        title: 'Solid Group · AABB',
        description: 'Bounding Box가 하나의 Solid Group이며 월드 축에 정렬된 직육면체인지 확인합니다.'
      },
      bounding_box_center: {
        title: '중심 좌표',
        description: 'Bounding Box 중심의 X, Y 좌표가 0, 0인지 확인합니다.'
      },
      bounding_box_material: {
        title: '내부 재질',
        description: 'Bounding Box 내부 Face 앞·뒷면과 Edge에 지정된 재질이 없는지 확인합니다.'
      },
      bounding_box_model_bounds: {
        title: 'Modeling Bounds 일치',
        description: 'Bounding Box와 실제 Modeling Group의 월드 AABB가 일치하는지 확인합니다.'
      },
      bounding_box_tag: {
        title: 'Bounding Box Tag',
        description: 'Bounding Box Group에 boundingbox Tag가 지정되어 있는지 확인합니다.'
      }
    }.freeze

    class InspectionSession
      attr_reader :solid_count, :overlap_pair_count, :total_steps

      def initialize(inspector, bounding_box, active_rule_ids)
        @inspector = inspector
        @bounding_box = bounding_box
        @current_step = 0
        @solid_count = 0
        @overlap_pair_count = 0
        @steps = active_rule_ids.map do |rule_id|
          {
            rule_id: rule_id,
            rule_current: 1,
            rule_total: 1,
            label: RULE_DEFINITIONS.fetch(rule_id)[:title],
            action: -> { inspector.send(:run_rule, rule_id) }
          }
        end
        @total_steps = @steps.length
      end

      def advance
        return completed_payload if complete?

        step = @steps.fetch(@current_step)
        rule = @inspector.send(:rule_result, step[:rule_id])
        rule[:status] = 'running'
        step[:action].call
        @current_step += 1
        rule[:status] = 'completed'
        payload = {
          ok: true,
          completed: complete?,
          current: @current_step,
          total: total_steps,
          percent: ((@current_step.to_f / total_steps) * 100).round,
          label: step[:label],
          rule_id: step[:rule_id].to_s,
          rule_current: step[:rule_current],
          rule_total: step[:rule_total],
          issue_count: @inspector.send(:current_issue_count),
          rule: @inspector.send(:rule_result, step[:rule_id])
        }
        payload[:inspection] = @inspector.send(:inspection_result, @bounding_box) if complete?
        payload
      end

      def complete?
        @current_step >= total_steps
      end

      def cancel
        return cancelled_payload if @cancelled

        @cancelled = true
        @inspector.send(:cancel_incomplete_rules)
        cancelled_payload
      end

      private

      def completed_payload
        {
          ok: true,
          completed: true,
          current: total_steps,
          total: total_steps,
          percent: 100,
          label: '점검 완료',
          issue_count: @inspector.send(:current_issue_count),
          inspection: @inspector.send(:inspection_result, @bounding_box)
        }
      end

      def cancelled_payload
        {
          ok: true,
          completed: true,
          cancelled: true,
          current: @current_step,
          total: total_steps,
          percent: total_steps.zero? ? 0 : ((@current_step.to_f / total_steps) * 100).round,
          label: '점검 취소됨',
          issue_count: @inspector.send(:current_issue_count),
          inspection: @inspector.send(:inspection_result, @bounding_box)
        }
      end
    end

    def inspect(
      bounding_box,
      modeling_group,
      ancestor_path = [],
      enabled_rule_ids = nil
    )
      session = begin_inspection(
        bounding_box,
        modeling_group,
        ancestor_path,
        enabled_rule_ids
      )
      session.advance until session.complete?
      inspection_result(bounding_box)
    end

    def begin_inspection(
      bounding_box,
      modeling_group,
      ancestor_path = [],
      enabled_rule_ids = nil
    )
      @bounding_box = bounding_box
      @modeling_group = modeling_group
      if ancestor_path.is_a?(Hash)
        @bounding_box_ancestor_path = Array(ancestor_path[:bounding_box])
        @modeling_ancestor_path = Array(ancestor_path[:modeling])
      else
        @bounding_box_ancestor_path = Array(ancestor_path)
        @modeling_ancestor_path = Array(ancestor_path)
      end
      @active_rule_ids = normalize_rule_ids(enabled_rule_ids)
      @rules = build_rules
      @bounding_box_bounds = transformed_bounds(@bounding_box, @bounding_box_ancestor_path)
      @modeling_bounds = transformed_bounds(@modeling_group, @modeling_ancestor_path)
      InspectionSession.new(self, bounding_box, @active_rule_ids)
    end

    def remove_materials(bounding_box)
      removed_count = 0
      each_entity(bounding_box) do |entity|
        case entity_type(entity)
        when 'Face'
          if material?(entity)
            entity.material = nil
            removed_count += 1
          end
          if back_material?(entity)
            entity.back_material = nil
            removed_count += 1
          end
        when 'Edge'
          next unless material?(entity)

          entity.material = nil
          removed_count += 1
        end
      end
      removed_count
    end

    def world_center_xy(group, ancestor_path = [])
      bounds = transformed_bounds(group, ancestor_path)
      return nil unless bounds

      2.times.map { |axis| (bounds[:min][axis] + bounds[:max][axis]) / 2.0 }
    end

    def model_bounds_match?(bounding_box, modeling_group, ancestor_path = {})
      bounding_box_path = ancestor_path.is_a?(Hash) ? Array(ancestor_path[:bounding_box]) : Array(ancestor_path)
      modeling_path = ancestor_path.is_a?(Hash) ? Array(ancestor_path[:modeling]) : Array(ancestor_path)
      bounding_box_bounds = transformed_bounds(bounding_box, bounding_box_path)
      modeling_bounds = transformed_bounds(modeling_group, modeling_path)
      return false unless bounding_box_bounds && modeling_bounds

      bounds_equal?(bounding_box_bounds, modeling_bounds)
    end

    private

    def run_rule(rule_id)
      case rule_id
      when :bounding_box_solid_aabb
        inspect_solid_aabb
      when :bounding_box_center
        inspect_center
      when :bounding_box_material
        inspect_materials
      when :bounding_box_model_bounds
        inspect_model_bounds
      when :bounding_box_tag
        inspect_tag
      end
    end

    def inspect_solid_aabb
      unless solid?(@bounding_box)
        add_issue(
          :bounding_box_solid_aabb,
          'bounding_box_not_solid',
          'Bounding Box Group이 Solid Group이 아닙니다.'
        )
        return
      end
      return if aabb_solid?(@bounding_box, @bounding_box_bounds)

      add_issue(
        :bounding_box_solid_aabb,
        'bounding_box_not_aabb',
        'Bounding Box 형상이 월드 X, Y, Z축에 정렬된 직육면체가 아닙니다.'
      )
    end

    def inspect_center
      return add_bounds_failure(:bounding_box_center) unless @bounding_box_bounds

      center = 3.times.map do |axis|
        (@bounding_box_bounds[:min][axis] + @bounding_box_bounds[:max][axis]) / 2.0
      end
      return if center[0].abs <= LINEAR_TOLERANCE_INCHES &&
                center[1].abs <= LINEAR_TOLERANCE_INCHES

      add_issue(
        :bounding_box_center,
        'bounding_box_center_offset',
        format(
          'Bounding Box 중심이 (%.3f, %.3f) mm입니다. X, Y 중심은 (0, 0)이어야 합니다.',
          center[0] * 25.4,
          center[1] * 25.4
        )
      )
    end

    def inspect_materials
      material_count = 0
      each_entity(@bounding_box) do |entity|
        case entity_type(entity)
        when 'Face'
          material_count += 1 if material?(entity)
          material_count += 1 if back_material?(entity)
        when 'Edge'
          material_count += 1 if material?(entity)
        end
      end
      return if material_count.zero?

      rule = @rules.fetch(:bounding_box_material)
      check = rule.fetch(:checks).first
      check[:count] = material_count
      rule[:count] = material_count
    end

    def inspect_model_bounds
      unless @bounding_box_bounds && @modeling_bounds
        add_bounds_failure(:bounding_box_model_bounds)
        return
      end
      return if bounds_equal?(@bounding_box_bounds, @modeling_bounds)

      add_issue(
        :bounding_box_model_bounds,
        'bounding_box_model_mismatch',
        'Bounding Box의 월드 범위가 실제 Modeling Group의 Bounding Box와 일치하지 않습니다.'
      )
    end

    def inspect_tag
      tag = @bounding_box.layer if @bounding_box.respond_to?(:layer)
      return if tag&.respond_to?(:name) && tag.name == TAG_NAME

      add_issue(
        :bounding_box_tag,
        'bounding_box_tag_missing',
        'Bounding Box Group에 boundingbox Tag가 지정되지 않았습니다.'
      )
    end

    def aabb_solid?(group, bounds)
      return false unless bounds
      return false unless 3.times.all? do |axis|
        bounds[:max][axis] - bounds[:min][axis] > LINEAR_TOLERANCE_INCHES
      end

      transformation = group_world_transformation(group, @bounding_box_ancestor_path)
      faces = group_entities(group).select { |entity| entity_type(entity) == 'Face' }
      return false if faces.empty?

      boundary_planes = {}
      valid = faces.all? do |face|
        points = face_vertices(face).map do |vertex|
          transform_point(vertex.position, transformation)
        end
        next false if points.length < 3

        coordinates = points.map { |point| [point.x.to_f, point.y.to_f, point.z.to_f] }
        constant_axes = 3.times.select do |axis|
          values = coordinates.map { |row| row[axis] }
          values.max - values.min <= LINEAR_TOLERANCE_INCHES
        end
        next false unless constant_axes.length == 1

        axis = constant_axes.first
        value = coordinates.sum { |row| row[axis] } / coordinates.length.to_f
        side = if (value - bounds[:min][axis]).abs <= LINEAR_TOLERANCE_INCHES
                 :min
               elsif (value - bounds[:max][axis]).abs <= LINEAR_TOLERANCE_INCHES
                 :max
               end
        next false unless side

        boundary_planes[[axis, side]] = true
        true
      end
      valid && boundary_planes.length == 6
    rescue StandardError
      false
    end

    def transformed_bounds(group, ancestor_path)
      bounds = { min: [nil, nil, nil], max: [nil, nil, nil], point_count: 0 }
      collect_geometry_bounds(group, group_world_transformation(group, ancestor_path), bounds)
      return nil if bounds[:point_count].zero?

      bounds.delete(:point_count)
      bounds
    rescue StandardError
      nil
    end

    def collect_geometry_bounds(container, transformation, bounds)
      entities = group_entities(container)
      edges = entities.select do |entity|
        entity_type(entity) == 'Edge' && !entity_vertices(entity).empty?
      end
      geometry = if edges.empty?
                   entities.select { |entity| entity_type(entity) == 'Face' }
                 else
                   edges
                 end
      geometry.each do |entity|
        entity_vertices(entity).each do |vertex|
          expand_bounds(bounds, transform_point(vertex.position, transformation))
        end
      end

      entities.each do |entity|
        case entity_type(entity)
        when 'Group', 'ComponentInstance'
          child_transformation = compose_transformation(
            transformation,
            entity_transformation(entity)
          )
          collect_geometry_bounds(entity, child_transformation, bounds)
        end
      end
    end

    def expand_bounds(bounds, point)
      coordinates = [point.x.to_f, point.y.to_f, point.z.to_f]
      3.times do |axis|
        value = coordinates[axis]
        bounds[:min][axis] = value if bounds[:min][axis].nil? || value < bounds[:min][axis]
        bounds[:max][axis] = value if bounds[:max][axis].nil? || value > bounds[:max][axis]
      end
      bounds[:point_count] += 1
    end

    def group_world_transformation(group, ancestor_path)
      compose_transformation(path_transformation(ancestor_path), entity_transformation(group))
    end

    def path_transformation(path)
      Array(path).reduce(nil) do |combined, entity|
        compose_transformation(combined, entity_transformation(entity))
      end
    end

    def compose_transformation(parent, child)
      return child unless parent
      return parent unless child

      parent * child
    end

    def transform_point(point, transformation)
      return point unless transformation
      return point.transform(transformation) if point.respond_to?(:transform)

      transformation * point
    end

    def bounds_equal?(first, second)
      %i[min max].all? do |side|
        3.times.all? do |axis|
          (first[side][axis] - second[side][axis]).abs <= LINEAR_TOLERANCE_INCHES
        end
      end
    end

    def add_bounds_failure(rule_id)
      add_issue(rule_id, 'bounding_box_bounds_unavailable', 'Group Bounding Box를 계산할 수 없습니다.')
    end

    def add_issue(rule_id, code, message)
      rule = @rules.fetch(rule_id)
      rule[:count] += 1
      if rule[:items].length < MAX_DETAILS_PER_RULE
        rule[:items] << {
          code: code,
          type: RULE_DEFINITIONS.fetch(rule_id)[:title],
          message: message,
          path: entity_name(@bounding_box),
          entity_id: entity_identifier(@bounding_box)
        }
      else
        rule[:truncated] = true
      end
    end

    def build_rules
      RULE_DEFINITIONS.each_with_object({}) do |(key, definition), rules|
        rules[key] = {
          id: key.to_s,
          title: definition[:title],
          description: definition[:description],
          status: 'pending',
          count: 0,
          truncated: false,
          show_details: true,
          items: []
        }
      end.tap do |rules|
        rules[:bounding_box_material][:checks] = [{
          id: 'bounding_box_material',
          title: 'Face · Edge Material',
          description: 'Face 앞·뒷면과 Edge에는 재질이 없어야 합니다.',
          count: 0,
          truncated: false,
          show_details: false,
          items: []
        }]
      end
    end

    def normalize_rule_ids(rule_ids)
      return RULE_DEFINITIONS.keys if rule_ids.nil?

      requested = Array(rule_ids).map(&:to_s)
      selected = RULE_DEFINITIONS.keys.select { |key| requested.include?(key.to_s) }
      raise ArgumentError, '점검할 항목을 하나 이상 선택하세요.' if selected.empty?

      selected
    end

    def current_issue_count
      @active_rule_ids.sum { |rule_id| @rules.fetch(rule_id)[:count] }
    end

    def rule_result(rule_id)
      @rules.fetch(rule_id)
    end

    def inspection_result(root)
      active_rules = @active_rule_ids.map { |key| @rules.fetch(key) }
      cancelled = active_rules.any? { |rule| rule[:status] == 'cancelled' }
      {
        ok: true,
        root: entity_summary(root),
        modeling_root: @modeling_group && entity_summary(@modeling_group),
        model_bounds_match: !!(@bounding_box_bounds && @modeling_bounds &&
          bounds_equal?(@bounding_box_bounds, @modeling_bounds)),
        cancelled: cancelled,
        passed: !cancelled && active_rules.all? { |rule| rule[:count].zero? },
        issue_count: current_issue_count,
        rules: active_rules
      }
    end

    def cancel_incomplete_rules
      @active_rule_ids.each do |rule_id|
        rule = @rules.fetch(rule_id)
        rule[:status] = 'cancelled' unless rule[:status] == 'completed'
      end
    end

    def each_entity(group, &block)
      group_entities(group).each do |entity|
        block.call(entity)
        each_entity(entity, &block) if entity_type(entity) == 'Group'
      end
    end

    def group_entities(group)
      entities = if group.respond_to?(:entities)
                   group.entities
                 elsif group.respond_to?(:definition)
                   group.definition.entities
                 end
      entities&.respond_to?(:to_a) ? entities.to_a : Array(entities)
    end

    def face_vertices(face)
      entity_vertices(face)
    end

    def entity_vertices(entity)
      entity.respond_to?(:vertices) ? Array(entity.vertices) : []
    end

    def solid?(group)
      group.respond_to?(:manifold?) && group.manifold?
    rescue StandardError
      false
    end

    def material?(entity)
      entity.respond_to?(:material) && !entity.material.nil?
    end

    def back_material?(entity)
      entity.respond_to?(:back_material) && !entity.back_material.nil?
    end

    def entity_transformation(entity)
      entity.transformation if entity&.respond_to?(:transformation)
    end

    def entity_type(entity)
      entity.respond_to?(:typename) ? entity.typename.to_s : entity.class.name.split('::').last
    end

    def entity_name(entity)
      name = entity.respond_to?(:name) ? entity.name.to_s.strip : ''
      return name unless name.empty?

      "Group ##{entity_identifier(entity)}"
    end

    def entity_identifier(entity)
      return entity.persistent_id if entity.respond_to?(:persistent_id)
      return entity.entityID if entity.respond_to?(:entityID)

      entity.object_id
    end

    def entity_summary(entity)
      {
        name: entity_name(entity),
        entity_id: entity_identifier(entity)
      }
    end
  end
end
