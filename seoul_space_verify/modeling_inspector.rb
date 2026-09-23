# frozen_string_literal: true
# encoding: UTF-8

require_relative 'material_transparency_cache'
require_relative 'face_orientation_inspector'
require_relative 'solid_overlap_inspector'

module SeoulSpaceVerify
  class ModelingInspector
    MAX_DETAILS_PER_RULE = 200

    class InspectionSession
      attr_reader :solid_count, :overlap_pair_count, :total_steps

      def initialize(inspector, root, contexts, overlap_pairs, enabled_rule_ids, on_finish = nil)
        @inspector = inspector
        @root = root
        @on_finish = on_finish
        @finished = false
        @current_step = 0
        solid_contexts = contexts.select { |context| context[:leaf] && context[:solid] }
        reversed_steps = if solid_contexts.empty?
                           [empty_reversed_step]
                         else
                           solid_contexts.each_with_index.map do |context, index|
                             reversed_step(context, index, solid_contexts.length)
                           end
                         end
        @solid_count = solid_contexts.length
        overlap_steps = if overlap_pairs.empty?
                          [empty_overlap_step]
                        else
                          overlap_pairs.each_with_index.map do |pair, index|
                            overlap_step(pair, index, overlap_pairs.length)
                          end
                        end
        @overlap_pair_count = overlap_pairs.length
        @steps = []
        @steps << {
          rule_id: :solid_leaf,
          rule_current: 1,
          rule_total: 1,
          label: 'Solid Group 확인',
          publish: true,
          action: lambda {
            inspector.send(:inspect_solid_contexts, contexts)
            inspector.send(:inspect_structure_contexts, contexts)
          }
        } if enabled_rule_ids.include?(:solid_leaf)
        @steps << {
          rule_id: :material,
          rule_current: 1,
          rule_total: 1,
          label: '재질 검사',
          publish: true,
          action: -> { inspector.send(:inspect_material_contexts, contexts) }
        } if enabled_rule_ids.include?(:material)
        @steps << {
          rule_id: :edge,
          rule_current: 1,
          rule_total: 1,
          label: 'Edge 검사',
          publish: true,
          action: -> { inspector.send(:inspect_edge_contexts, contexts) }
        } if enabled_rule_ids.include?(:edge)
        @steps.concat(reversed_steps) if enabled_rule_ids.include?(:reversed_face)
        @steps.concat(overlap_steps) if enabled_rule_ids.include?(:solid_overlap)
        @total_steps = @steps.length
      end

      def advance
        return completed_payload if complete?

        step = @steps.fetch(@current_step)
        step[:action].call
        @current_step += 1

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
          rule: step[:publish] ? @inspector.send(:rule_result, step[:rule_id]) : nil
        }
        payload[:inspection] = @inspector.send(:inspection_result, @root) if complete?
        finish if complete?
        payload
      rescue StandardError
        finish
        raise
      end

      def complete?
        @current_step >= total_steps
      end

      def cancel
        finish
      end

      private

      def reversed_step(context, index, count)
        {
          rule_id: :reversed_face,
          rule_current: index + 1,
          rule_total: count,
          label: "뒤집힌 Face 검사 #{index + 1} / #{count} Solid",
          publish: index == count - 1,
          action: -> { @inspector.send(:inspect_reversed_context, context) }
        }
      end

      def empty_reversed_step
        {
          rule_id: :reversed_face,
          rule_current: 1,
          rule_total: 1,
          label: '뒤집힌 Face 검사 0 / 0 Solid',
          publish: true,
          action: -> {}
        }
      end

      def overlap_step(pair, index, count)
        {
          rule_id: :solid_overlap,
          rule_current: index + 1,
          rule_total: count,
          label: "Solid 겹침 검사 #{index + 1} / #{count} Pair",
          publish: index == count - 1,
          action: -> { @inspector.send(:inspect_overlap_pair, pair) }
        }
      end

      def empty_overlap_step
        {
          rule_id: :solid_overlap,
          rule_current: 1,
          rule_total: 1,
          label: 'Solid 겹침 검사 0 / 0 Pair',
          publish: true,
          action: -> {}
        }
      end

      def completed_payload
        finish
        {
          ok: true,
          completed: true,
          current: total_steps,
          total: total_steps,
          percent: 100,
          label: '점검 완료',
          issue_count: @inspector.send(:current_issue_count),
          inspection: @inspector.send(:inspection_result, @root)
        }
      end

      def finish
        return if @finished

        @finished = true
        @on_finish&.call
      end
    end

    RULE_DEFINITIONS = {
      solid_leaf: {
        title: 'Solid Group 확인',
        description: '말단 Group의 Solid 여부와 Component Instance, 계층 중 Raw-Geometry 존재 여부를 확인합니다.'
      },
      material: {
        title: '재질 검사',
        description: '앞면 재질 누락과 Group, 불투명 앞면의 뒷면 재질을 확인합니다.'
      },
      edge: {
        title: 'Edge 검사',
        description: 'Edge Material과 Soften Coplanar 사용 여부를 확인합니다.'
      },
      reversed_face: {
        title: '뒤집힌 Face 검사',
        description: '말단 Solid Group에서 안쪽을 향하는 Face를 확인합니다.'
      },
      solid_overlap: {
        title: 'Solid 겹침 검사',
        description: '말단 Solid Group 사이에 체적이 겹치는 부분이 있는지 확인합니다.'
      }
    }.freeze

    SOLID_GROUP_CHECK_DEFINITIONS = {
      non_solid_leaf: {
        title: 'Non-Solid',
        description: '말단 Group이 Solid Group이 아닌 경우를 확인합니다.'
      },
      component: {
        title: 'Component Instance 존재',
        description: 'Group 계층에 포함된 Component Instance를 확인합니다.'
      },
      raw_geometry: {
        title: 'Raw-Geometry (Edge, Face)',
        description: '하위 Group이 있는 계층에 직접 포함된 Edge와 Face를 확인합니다.'
      }
    }.freeze

    MATERIAL_CHECK_DEFINITIONS = {
      unpainted_front_face: {
        title: '앞면 재질 누락',
        description: '상위 Group에서도 상속받을 재질이 없는 앞면을 확인합니다.'
      },
      group_material: {
        title: 'Group Material',
        description: 'Group 단위에 적용된 Material을 확인합니다.'
      },
      back_face_material: {
        title: '뒷면 재질',
        description: '불투명한 앞면의 뒷면 재질을 확인합니다.'
      }
    }.freeze

    RM_MATERIAL_CHECK_DEFINITIONS = MATERIAL_CHECK_DEFINITIONS.reject do |key, _definition|
      key == :back_face_material
    end.merge(
      edge_material: {
        title: 'Edge Material',
        description: 'Edge 단위에 적용된 Material을 확인합니다.',
        show_details: false
      },
      missing_back_face_material: {
        title: '뒷면 재질 누락',
        description: '뒷면에 재질이 지정되지 않은 Face를 확인합니다.'
      }
    ).freeze

    EDGE_CHECK_DEFINITIONS = {
      edge_material: {
        title: 'Edge Material',
        description: 'Edge 단위에 적용된 Material을 확인합니다.',
        show_details: false
      },
      soften_coplanar: {
        title: 'Soften Coplanar',
        description: 'Blender 작업 시 오류를 유발할 수 있어 제거가 필요한, 서로 coplanar한 두 Face 사이의 Soften Coplanar 상태를 확인합니다.',
        show_details: false
      }
    }.freeze

    def initialize(
      face_orientation_inspector = FaceOrientationInspector.new,
      solid_overlap_inspector = SolidOverlapInspector.new
    )
      @face_orientation_inspector = face_orientation_inspector
      @solid_overlap_inspector = solid_overlap_inspector
    end

    def inspect(
      root,
      ancestor_path = [],
      enabled_rule_ids = nil,
      inspection_type = 'modeling',
      overlap_scope = 'all'
    )
      session = begin_inspection(
        root,
        ancestor_path,
        enabled_rule_ids,
        inspection_type,
        overlap_scope
      )
      session.advance until session.complete?
      inspection_result(root)
    end

    def begin_inspection(
      root,
      ancestor_path = [],
      enabled_rule_ids = nil,
      inspection_type = 'modeling',
      overlap_scope = 'all'
    )
      @inspection_type = inspection_type.to_s == 'rm' ? 'rm' : 'modeling'
      @overlap_scope = overlap_scope.to_s == 'visible' ? 'visible' : 'all'
      @active_rule_ids = normalize_rule_ids(enabled_rule_ids)
      @rules = build_rules
      @material_transparency = MaterialTransparencyCache.new
      @overlap_geometry_cache = {}
      @grouped_issue_items = {}
      @overlap_geometry_cache_by_type ||= {}
      @overlap_geometry_cache_by_type[@inspection_type] = @overlap_geometry_cache
      @overlap_parent_transformation = path_transformation(ancestor_path)
      @overlap_session_started = false
      @overlap_session_contexts = []
      contexts = []
      @overlap_target_entities = parent_entities(root)
      collect_group_contexts(
        root,
        [entity_name(root)],
        Array(ancestor_path) + [root],
        nil,
        entity_transformation(root),
        contexts,
        Array(ancestor_path).all? { |entity| entity_visible_state?(entity) }
      )
      overlap_contexts = []
      overlap_pairs = if @active_rule_ids.include?(:solid_overlap)
                        overlap_contexts = if @overlap_scope == 'visible'
                                             contexts.select { |context| context[:visible] }
                                           else
                                             contexts
                                           end
                        @solid_overlap_inspector.candidate_pairs(overlap_contexts)
                      else
                        []
                      end
      @overlap_session_contexts = overlap_contexts.select do |context|
        context[:leaf] && context[:solid]
      end
      InspectionSession.new(
        self,
        root,
        contexts,
        overlap_pairs,
        @active_rule_ids,
        -> { finish_overlap_session }
      )
    end

    def overlap_geometry(entity_ids, inspection_type = nil)
      cache = if inspection_type
                (@overlap_geometry_cache_by_type || {})[inspection_type.to_s]
              else
                @overlap_geometry_cache
              end
      (cache || {})[overlap_cache_key(entity_ids)]
    end

    def reverse_all_reversed_faces(root, entity_ids = nil)
      ids = Array(entity_ids).map(&:to_s).reject(&:empty?).uniq
      return reverse_reversed_faces_in_group(root) if entity_ids.nil?

      reverse_faces_by_ids_in_group(root, ids.each_with_object({}) { |id, memo| memo[id] = true })
    end

    def disable_all_soften_coplanar_edges(root)
      disable_soften_coplanar_edges_in_group(root)
    end

    private

    def reverse_faces_by_ids_in_group(group, id_set)
      entities = group.entities.to_a
      child_groups = entities.select { |entity| entity_type(entity) == 'Group' }

      if child_groups.empty?
        return 0 unless solid?(group)

        reversed_count = 0
        entities.each do |entity|
          next unless entity_type(entity) == 'Face'
          next unless id_set[entity_identifier(entity).to_s]
          raise '뒤집힌 Face를 수정할 수 없습니다.' unless entity.respond_to?(:reverse!)

          entity.reverse!
          reversed_count += 1
        end
        return reversed_count
      end

      child_groups.sum { |child| reverse_faces_by_ids_in_group(child, id_set) }
    end

    def reverse_reversed_faces_in_group(group)
      entities = group.entities.to_a
      child_groups = entities.select { |entity| entity_type(entity) == 'Group' }

      if child_groups.empty?
        return 0 unless solid?(group)

        faces = @face_orientation_inspector.reversed_faces(group)
        faces.each do |face|
          raise '뒤집힌 Face를 수정할 수 없습니다.' unless face.respond_to?(:reverse!)

          face.reverse!
        end
        return faces.length
      end

      child_groups.sum { |child| reverse_reversed_faces_in_group(child) }
    end

    def disable_soften_coplanar_edges_in_group(group)
      count = 0
      group.entities.to_a.each do |entity|
        case entity_type(entity)
        when 'Edge'
          next unless soften_coplanar_edge?(entity)
          raise 'Edge의 Soften Coplanar 설정을 변경할 수 없습니다.' unless entity.respond_to?(:soft=)

          entity.soft = false
          count += 1
        when 'Group'
          count += disable_soften_coplanar_edges_in_group(entity)
        end
      end
      count
    end

    def build_rules
      rules = RULE_DEFINITIONS.each_with_object({}) do |(key, definition), memo|
        memo[key] = {
          id: key.to_s,
          title: definition[:title],
          description: definition[:description],
          count: 0,
          truncated: false,
          show_details: definition.fetch(:show_details, true),
          entity_ids: [],
          items: []
        }
      end

      if rm_inspection?
        rules[:material][:description] =
          '앞면과 뒷면 재질 누락 및 Group, Edge 재질을 확인합니다.'
      end

      rules[:solid_leaf][:checks] = SOLID_GROUP_CHECK_DEFINITIONS.map do |key, definition|
        {
          id: key.to_s,
          title: definition[:title],
          description: definition[:description],
          count: 0,
          truncated: false,
          show_details: definition.fetch(:show_details, true),
          entity_ids: [],
          items: []
        }
      end

      rules[:material][:checks] = material_check_definitions.map do |key, definition|
        {
          id: key.to_s,
          title: definition[:title],
          description: definition[:description],
          count: 0,
          truncated: false,
          show_details: definition.fetch(:show_details, true),
          entity_ids: [],
          items: []
        }
      end

      rules[:edge][:checks] = EDGE_CHECK_DEFINITIONS.map do |key, definition|
        {
          id: key.to_s,
          title: definition[:title],
          description: definition[:description],
          count: 0,
          truncated: false,
          show_details: definition.fetch(:show_details, true),
          entity_ids: [],
          items: []
        }
      end

      rules
    end

    def normalize_rule_ids(rule_ids)
      available_rule_ids = rm_inspection? ? RULE_DEFINITIONS.keys.reject { |key| key == :edge } : RULE_DEFINITIONS.keys
      return available_rule_ids if rule_ids.nil?

      requested = Array(rule_ids).map(&:to_s)
      selected = available_rule_ids.select { |key| requested.include?(key.to_s) }
      raise ArgumentError, '점검할 항목을 하나 이상 선택하세요.' if selected.empty?

      selected
    end

    def collect_group_contexts(
      group,
      path,
      instance_path,
      inherited_material,
      transformation,
      contexts,
      ancestors_visible
    )
      visible = ancestors_visible && entity_visible_state?(group)
      effective_material = material?(group) ? group.material : inherited_material
      entities = group.entities.to_a
      child_groups = entities.select { |entity| entity_type(entity) == 'Group' }
      leaf = child_groups.empty?
      contexts << {
        group: group,
        path: path,
        instance_path: instance_path,
        inherited_material: inherited_material,
        effective_material: effective_material,
        entities: entities,
        leaf: leaf,
        solid: leaf && solid?(group),
        visible: visible,
        transformation: transformation
      }
      child_groups.each do |child|
        collect_group_contexts(
          child,
          path + [entity_name(child)],
          instance_path + [child],
          effective_material,
          compose_transformation(transformation, entity_transformation(child)),
          contexts,
          visible
        )
      end
    end

    def inspect_solid_contexts(contexts)
      contexts.each do |context|
        next unless context[:leaf] && !context[:solid]

        inspect_leaf_solidity(
          context[:group],
          context[:path],
          context[:instance_path]
        )
      end
    end

    def inspect_reversed_context(context)
      inspect_reversed_faces(
        context[:group],
        context[:path],
        context[:instance_path]
      )
    end

    def inspect_overlap_pair(pair)
      prepare_overlap_session
      first, second = pair
      result = @solid_overlap_inspector.inspect_pair(
        first,
        second,
        @overlap_target_entities,
        @overlap_parent_transformation
      )
      if result[:ok] && result[:overlap]
        displayed = add_overlap_issue(first, second, result)
        cache_overlap_geometry(first, second, result[:overlay_geometry]) if displayed
      elsif !result[:ok]
        add_overlap_failure(first, second, result[:message])
      end
    end

    def prepare_overlap_session
      return if @overlap_session_started

      if @solid_overlap_inspector.respond_to?(:begin_session)
        @solid_overlap_inspector.begin_session(
          @overlap_session_contexts,
          @overlap_target_entities
        )
      end
      @overlap_session_started = true
    end

    def finish_overlap_session
      return unless @overlap_session_started

      @solid_overlap_inspector.end_session if @solid_overlap_inspector.respond_to?(:end_session)
    ensure
      @overlap_session_started = false
    end

    def add_overlap_issue(first, second, result)
      volume = result[:volume_mm3].to_f
      add_pair_issue(
        'solid_overlap',
        first,
        second,
        format('두 Solid Group이 약 %.3f mm³ 겹칩니다.', volume)
      )
    end

    def add_overlap_failure(first, second, message)
      add_pair_issue(
        'solid_overlap_check_failed',
        first,
        second,
        "Solid 교차 검사를 완료하지 못했습니다: #{message}"
      )
    end

    def add_pair_issue(code, first, second, message)
      rule = @rules.fetch(:solid_overlap)
      rule[:count] += 1
      if rule[:items].length >= MAX_DETAILS_PER_RULE
        rule[:truncated] = true
        return false
      end

      first_group = first[:group]
      second_group = second[:group]
      rule[:items] << {
        code: code,
        type: 'Group Pair',
        entity_id: "#{entity_identifier(first_group)}, #{entity_identifier(second_group)}",
        path: "#{first[:path].join(' / ')} ↔ #{second[:path].join(' / ')}",
        message: message,
        focus_pid_path: nil,
        focus_pid_paths: [
          persistent_id_path(first[:instance_path]),
          persistent_id_path(second[:instance_path])
        ]
      }
      true
    end

    def cache_overlap_geometry(first, second, geometry)
      return unless geometry

      ids = [first[:group], second[:group]].map { |group| entity_identifier(group) }
      @overlap_geometry_cache[overlap_cache_key(ids)] = geometry
    end

    def overlap_cache_key(entity_ids)
      Array(entity_ids).map { |id| Integer(id) }.sort.join(':')
    rescue ArgumentError, TypeError
      Array(entity_ids).map(&:to_s).sort.join(':')
    end

    def inspect_material_contexts(contexts)
      contexts.each do |context|
        inspect_group_material(context[:group], context[:path], context[:instance_path])
        context[:entities].each do |entity|
          inspect_material(
            entity,
            context[:group],
            context[:path],
            context[:instance_path],
            context[:effective_material]
          )
        end
      end
    end

    def inspect_edge_contexts(contexts)
      contexts.each do |context|
        context[:entities].each do |entity|
          next unless entity_type(entity) == 'Edge'

          add_issue(
            :edge,
            'edge_material',
            entity,
            context[:path],
            'Edge 단위에 Material이 적용되어 있습니다.'
          ) if material?(entity)

          add_issue(
            :edge,
            'soften_coplanar',
            entity,
            context[:path],
            'Coplanar Face 사이 Edge의 soft 상태가 활성화되어 있습니다.'
          ) if soften_coplanar_edge?(entity)
        end
      end
    end

    def inspect_structure_contexts(contexts)
      contexts.each do |context|
        context[:entities].each do |entity|
          inspect_structure(
            entity,
            context[:group],
            context[:path],
            context[:leaf],
            context[:instance_path]
          )
        end
      end
    end

    def current_issue_count
      @active_rule_ids.sum { |rule_id| @rules.fetch(rule_id)[:count] }
    end

    def rule_result(rule_id)
      @rules.fetch(rule_id)
    end

    def inspection_result(root)
      {
        ok: true,
        root: entity_summary(root),
        passed: @rules.values.all? { |rule| rule[:count].zero? },
        issue_count: current_issue_count,
        rules: @active_rule_ids.map { |key| @rules.fetch(key) }
      }
    end

    def inspect_leaf_solidity(group, path, instance_path)
      add_issue(
        :solid_leaf,
        'non_solid_leaf',
        group,
        path,
        '말단 Group이 Solid Group이 아닙니다.',
        focus_path: instance_path
      )
    end

    def inspect_reversed_faces(group, path, instance_path)
      @face_orientation_inspector.reversed_faces(group).each do |face|
        add_issue(
          :reversed_face,
          'reversed_face',
          face,
          path,
          'Face의 앞면이 Solid 내부를 향하고 있습니다.',
          focus_path: instance_path
        )
      end
    end

    def inspect_group_material(group, path, instance_path)
      return unless material?(group)

      add_issue(
        :material,
        'group_material',
        group,
        path,
        'Group 단위에 Material이 적용되어 있습니다.',
        focus_path: instance_path
      )
    end

    def inspect_material(entity, owner_group, owner_path, instance_path, inherited_material)
      case entity_type(entity)
      when 'Face'
        unless material?(entity) || inherited_material
          add_grouped_entity_issue(
            :material,
            'unpainted_front_face',
            owner_group,
            owner_path,
            instance_path,
            entity,
            '앞면 재질이 누락된 Face'
          )
        end

        if rm_inspection? && !back_material?(entity)
          add_grouped_entity_issue(
            :material,
            'missing_back_face_material',
            owner_group,
            owner_path,
            instance_path,
            entity,
            '뒷면 재질이 누락된 Face'
          )
        elsif !rm_inspection? && unnecessary_back_material?(entity, inherited_material)
          add_issue(
            :material,
            'back_face_material',
            entity,
            owner_path,
            '불투명한 앞면의 뒷면에 불필요한 재질이 적용되어 있습니다.',
            focus_path: instance_path
          )
        end
      when 'Edge'
        return unless rm_inspection? && material?(entity)

        add_issue(
          :material,
          'edge_material',
          entity,
          owner_path,
          'Edge 단위에 Material이 적용되어 있습니다.'
        )
      end
    end

    def inspect_structure(entity, owner_group, owner_path, leaf, instance_path)
      type = entity_type(entity)
      return if type == 'Group'
      return if leaf && %w[Face Edge].include?(type)

      if type == 'ComponentInstance'
        add_issue(
          :solid_leaf,
          'component',
          entity,
          owner_path,
          'Component Instance가 포함되어 있습니다. Group으로 변환해야 합니다.',
          focus_path: instance_path
        )
      elsif %w[Face Edge].include?(type)
        add_grouped_entity_issue(
          :solid_leaf,
          'raw_geometry',
          owner_group,
          owner_path,
          instance_path,
          entity,
          'Raw-Geometry (Edge, Face)'
        )
      end
    end

    def add_grouped_entity_issue(
      rule_id,
      code,
      owner_group,
      owner_path,
      instance_path,
      entity,
      item_label
    )
      rule = @rules.fetch(rule_id)
      detail_rule = detail_rule_for(rule, code)
      focus_pid_path = persistent_id_path(instance_path)
      key = [rule_id.to_s, code.to_s, focus_pid_path]
      item = @grouped_issue_items[key]

      unless item
        rule[:count] += 1
        detail_rule[:count] += 1 unless detail_rule.equal?(rule)
        return if detail_rule[:show_details] == false

        if detail_rule[:items].length >= MAX_DETAILS_PER_RULE
          detail_rule[:truncated] = true
          return
        end

        item = {
          code: code,
          type: 'Group',
          entity_id: entity_identifier(owner_group),
          entity_ids: [],
          path: owner_path.join(' / '),
          message: '',
          focus_pid_path: focus_pid_path
        }
        detail_rule[:items] << item
        @grouped_issue_items[key] = item
      end

      entity_id = entity_identifier(entity)
      item[:entity_ids] << entity_id unless item[:entity_ids].include?(entity_id)
      item[:message] = "#{item_label} #{item[:entity_ids].length}개가 있습니다."
    end

    def add_issue(rule_id, code, entity, owner_path, message, focus_path: nil)
      rule = @rules.fetch(rule_id)
      rule[:count] += 1

      detail_rule = detail_rule_for(rule, code)
      detail_rule[:count] += 1 unless detail_rule.equal?(rule)
      entity_id = entity_identifier(entity)
      detail_rule[:entity_ids] ||= []
      detail_rule[:entity_ids] << entity_id unless detail_rule[:entity_ids].include?(entity_id)
      return if detail_rule[:show_details] == false

      if detail_rule[:items].length >= MAX_DETAILS_PER_RULE
        detail_rule[:truncated] = true
        return
      end

      detail_rule[:items] << {
        code: code,
        type: display_type(entity_type(entity)),
        entity_id: entity_id,
        path: issue_path(entity, owner_path),
        message: message,
        focus_pid_path: persistent_id_path(focus_path)
      }
    end

    def detail_rule_for(rule, code)
      return rule unless rule[:checks]

      rule[:checks].find { |check| check[:id] == code } || rule
    end

    def persistent_id_path(entities)
      return nil unless entities

      entities.map { |entity| entity_identifier(entity) }.join('.')
    end

    def issue_path(entity, owner_path)
      return owner_path.join(' / ') if entity_type(entity) == 'Group'

      (owner_path + [entity_name(entity)]).join(' / ')
    end

    def entity_summary(entity)
      {
        name: entity_name(entity),
        entity_id: entity_identifier(entity)
      }
    end

    def entity_name(entity)
      name = entity.respond_to?(:name) ? entity.name.to_s.strip : ''
      return name unless name.empty?

      "#{display_type(entity_type(entity))} ##{entity_identifier(entity)}"
    end

    def entity_identifier(entity)
      return entity.persistent_id if entity.respond_to?(:persistent_id)
      return entity.entityID if entity.respond_to?(:entityID)

      entity.object_id
    end

    def entity_type(entity)
      return entity.typename.to_s if entity.respond_to?(:typename)

      entity.class.name.to_s.split('::').last
    end

    def display_type(type)
      {
        'DimensionLinear' => '치수',
        'DimensionRadial' => '반지름 치수',
        'Text' => '텍스트',
        'ComponentInstance' => 'Component',
        'ConstructionLine' => '가이드 선',
        'ConstructionPoint' => '가이드 점',
        'SectionPlane' => '단면 평면'
      }.fetch(type, type)
    end

    def material?(entity)
      entity.respond_to?(:material) && !entity.material.nil?
    end

    def back_material?(entity)
      entity.respond_to?(:back_material) && !entity.back_material.nil?
    end

    def soft_edge?(entity)
      entity.respond_to?(:soft?) && entity.soft?
    end

    def soften_coplanar_edge?(entity)
      return false unless soft_edge?(entity)
      return false unless entity.respond_to?(:faces)

      faces = entity.faces.to_a
      return false unless faces.length == 2
      return false unless faces.all? { |face| face.respond_to?(:normal) }

      first_normal = faces[0].normal
      second_normal = faces[1].normal
      return false unless first_normal && second_normal
      return false unless first_normal.respond_to?(:parallel?)

      first_normal.parallel?(second_normal)
    rescue StandardError
      false
    end

    def unnecessary_back_material?(face, inherited_material)
      effective_material = face.material || inherited_material
      back_material?(face) && !@material_transparency.transparent?(effective_material)
    end

    def material_check_definitions
      rm_inspection? ? RM_MATERIAL_CHECK_DEFINITIONS : MATERIAL_CHECK_DEFINITIONS
    end

    def rm_inspection?
      @inspection_type == 'rm'
    end

    def solid?(group)
      group.respond_to?(:manifold?) && group.manifold?
    rescue StandardError
      false
    end

    def entity_visible_state?(entity)
      return false if entity.respond_to?(:hidden?) && entity.hidden?

      layer = entity.layer if entity.respond_to?(:layer)
      layer_and_folders_visible?(layer)
    rescue StandardError
      false
    end

    def layer_and_folders_visible?(layer)
      current = layer
      while current
        return false if current.respond_to?(:visible?) && !current.visible?

        current = current.respond_to?(:folder) ? current.folder : nil
      end
      true
    end

    def parent_entities(entity)
      return nil unless entity.respond_to?(:parent)

      parent = entity.parent
      parent.respond_to?(:entities) ? parent.entities : nil
    rescue StandardError
      nil
    end

    def entity_transformation(entity)
      entity.transformation if entity.respond_to?(:transformation)
    rescue StandardError
      nil
    end

    def compose_transformation(parent, child)
      return child unless parent
      return parent unless child

      parent * child
    rescue StandardError
      child || parent
    end

    def path_transformation(instance_path)
      Array(instance_path).reduce(nil) do |transformation, entity|
        compose_transformation(transformation, entity_transformation(entity))
      end
    end
  end
end
