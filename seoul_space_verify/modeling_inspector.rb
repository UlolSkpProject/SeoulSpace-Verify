# frozen_string_literal: true
# encoding: UTF-8

require_relative 'material_transparency_cache'
require_relative 'face_orientation_inspector'

module SeoulSpaceVerify
  class ModelingInspector
    MAX_DETAILS_PER_RULE = 200

    class InspectionSession
      attr_reader :solid_count, :total_steps

      def initialize(inspector, root, contexts)
        @inspector = inspector
        @root = root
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
        @steps = [
          {
            rule_id: :solid_leaf,
            label: 'Leaf node Solid 검사',
            publish: true,
            action: -> { inspector.send(:inspect_solid_contexts, contexts) }
          },
          {
            rule_id: :structure,
            label: '모델링 계층 구조 검사',
            publish: true,
            action: -> { inspector.send(:inspect_structure_contexts, contexts) }
          },
          {
            rule_id: :material,
            label: 'Material 적용 상태 검사',
            publish: true,
            action: -> { inspector.send(:inspect_material_contexts, contexts) }
          },
          *reversed_steps
        ]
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
          issue_count: @inspector.send(:current_issue_count),
          rule: step[:publish] ? @inspector.send(:rule_result, step[:rule_id]) : nil
        }
        payload[:inspection] = @inspector.send(:inspection_result, @root) if complete?
        payload
      end

      def complete?
        @current_step >= total_steps
      end

      private

      def reversed_step(context, index, count)
        {
          rule_id: :reversed_face,
          label: "Reversed Face #{index + 1} / #{count} Solid",
          publish: index == count - 1,
          action: -> { @inspector.send(:inspect_reversed_context, context) }
        }
      end

      def empty_reversed_step
        {
          rule_id: :reversed_face,
          label: 'Reversed Face 0 / 0 Solid',
          publish: true,
          action: -> {}
        }
      end

      def completed_payload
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
    end

    RULE_DEFINITIONS = {
      solid_leaf: {
        title: 'Leaf node Solid 여부',
        description: '모든 말단 Group이 Solid Group인지 확인합니다.'
      },
      structure: {
        title: '모델링 계층 구조',
        description: '계층에는 Group만 허용하며 원시 형상은 말단 Group 내부에만 허용합니다.'
      },
      material: {
        title: 'Material 적용 상태',
        description: 'FrontFace 누락과 Group, Edge, 불투명 FrontFace의 BackFace Material을 확인합니다.'
      },
      reversed_face: {
        title: 'Reversed Face',
        description: '말단 Solid Group에서 안쪽을 향하는 Face를 확인합니다.'
      }
    }.freeze

    MATERIAL_CHECK_DEFINITIONS = {
      unpainted_front_face: {
        title: 'FrontFace Material 누락',
        description: '상위 Group에서도 상속받을 재질이 없는 FrontFace를 확인합니다.'
      },
      group_material: {
        title: 'Group Material',
        description: 'Group 단위에 적용된 Material을 확인합니다.'
      },
      edge_material: {
        title: 'Edge Material',
        description: 'Edge 단위에 적용된 Material을 확인합니다.',
        show_details: false
      },
      back_face_material: {
        title: 'BackFace Material',
        description: '불투명한 FrontFace의 BackFace Material을 확인합니다.'
      }
    }.freeze

    def initialize(face_orientation_inspector = FaceOrientationInspector.new)
      @face_orientation_inspector = face_orientation_inspector
    end

    def inspect(root, ancestor_path = [])
      session = begin_inspection(root, ancestor_path)
      session.advance until session.complete?
      inspection_result(root)
    end

    def begin_inspection(root, ancestor_path = [])
      @rules = build_rules
      @material_transparency = MaterialTransparencyCache.new
      contexts = []
      collect_group_contexts(
        root,
        [entity_name(root)],
        Array(ancestor_path) + [root],
        nil,
        contexts
      )
      InspectionSession.new(self, root, contexts)
    end

    private

    def build_rules
      rules = RULE_DEFINITIONS.each_with_object({}) do |(key, definition), memo|
        memo[key] = {
          id: key.to_s,
          title: definition[:title],
          description: definition[:description],
          count: 0,
          truncated: false,
          show_details: definition.fetch(:show_details, true),
          items: []
        }
      end

      rules[:material][:checks] = MATERIAL_CHECK_DEFINITIONS.map do |key, definition|
        {
          id: key.to_s,
          title: definition[:title],
          description: definition[:description],
          count: 0,
          truncated: false,
          show_details: definition.fetch(:show_details, true),
          items: []
        }
      end

      rules
    end

    def collect_group_contexts(group, path, instance_path, inherited_material, contexts)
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
        solid: leaf && solid?(group)
      }
      child_groups.each do |child|
        collect_group_contexts(
          child,
          path + [entity_name(child)],
          instance_path + [child],
          effective_material,
          contexts
        )
      end
    end

    def inspect_solid_contexts(contexts)
      contexts.each do |context|
        next unless context[:leaf] && !context[:solid]

        inspect_leaf_solidity(context[:group], context[:path])
      end
    end

    def inspect_reversed_context(context)
      inspect_reversed_faces(
        context[:group],
        context[:path],
        context[:instance_path]
      )
    end

    def inspect_material_contexts(contexts)
      contexts.each do |context|
        inspect_group_material(context[:group], context[:path], context[:instance_path])
        context[:entities].each do |entity|
          inspect_material(
            entity,
            context[:path],
            context[:instance_path],
            context[:effective_material]
          )
        end
      end
    end

    def inspect_structure_contexts(contexts)
      contexts.each do |context|
        context[:entities].each do |entity|
          inspect_structure(entity, context[:path], context[:leaf], context[:instance_path])
        end
      end
    end

    def current_issue_count
      @rules.values.sum { |rule| rule[:count] }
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
        rules: RULE_DEFINITIONS.keys.map { |key| @rules.fetch(key) }
      }
    end

    def inspect_leaf_solidity(group, path)
      add_issue(
        :solid_leaf,
        'non_solid_leaf',
        group,
        path,
        '말단 Group이 Solid Group이 아닙니다.'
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

    def inspect_material(entity, owner_path, instance_path, inherited_material)
      case entity_type(entity)
      when 'Face'
        unless material?(entity) || inherited_material
          add_issue(
            :material,
            'unpainted_front_face',
            entity,
            owner_path,
            'FrontFace와 상위 Group에 상속 가능한 Material이 없습니다.',
            focus_path: instance_path
          )
        end

        if unnecessary_back_material?(entity, inherited_material)
          add_issue(
            :material,
            'back_face_material',
            entity,
            owner_path,
            '불투명한 FrontFace의 BackFace에 불필요한 Material이 적용되어 있습니다.',
            focus_path: instance_path
          )
        end
      when 'Edge'
        return unless material?(entity)

        add_issue(
          :material,
          'edge_material',
          entity,
          owner_path,
          'Edge 단위에 Material이 적용되어 있습니다.'
        )
      end
    end

    def inspect_structure(entity, owner_path, leaf, instance_path)
      type = entity_type(entity)
      return if type == 'Group'
      return if leaf && %w[Face Edge].include?(type)

      code, message = structure_issue(type, leaf)
      add_issue(
        :structure,
        code,
        entity,
        owner_path,
        message,
        focus_path: code == 'raw_geometry' ? instance_path : nil
      )
    end

    def structure_issue(type, leaf)
      case type
      when 'ComponentInstance'
        ['component', 'Component Instance가 포함되어 있습니다. Group으로 변환해야 합니다.']
      when 'Text', 'DimensionLinear', 'DimensionRadial'
        ['annotation', "#{display_type(type)}가 포함되어 있습니다."]
      when 'Face', 'Edge'
        ['raw_geometry', '하위 Group이 있는 계층에 raw geometry가 포함되어 있습니다.']
      else
        code = leaf ? 'invalid_leaf_entity' : 'invalid_hierarchy_entity'
        [code, "허용되지 않은 #{display_type(type)} 객체가 포함되어 있습니다."]
      end
    end

    def add_issue(rule_id, code, entity, owner_path, message, focus_path: nil)
      rule = @rules.fetch(rule_id)
      rule[:count] += 1

      detail_rule = detail_rule_for(rule, code)
      detail_rule[:count] += 1 unless detail_rule.equal?(rule)
      return if detail_rule[:show_details] == false

      if detail_rule[:items].length >= MAX_DETAILS_PER_RULE
        detail_rule[:truncated] = true
        return
      end

      detail_rule[:items] << {
        code: code,
        type: display_type(entity_type(entity)),
        entity_id: entity_identifier(entity),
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

    def unnecessary_back_material?(face, inherited_material)
      effective_material = face.material || inherited_material
      back_material?(face) && !@material_transparency.transparent?(effective_material)
    end

    def solid?(group)
      group.respond_to?(:manifold?) && group.manifold?
    rescue StandardError
      false
    end
  end
end
