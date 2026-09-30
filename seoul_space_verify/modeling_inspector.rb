# frozen_string_literal: true
# encoding: UTF-8

require_relative 'material_transparency_cache'
require_relative 'face_orientation_inspector'
require_relative 'solid_overlap_inspector'
require_relative 'rm_modeling_tag_catalog'
require_relative 'rm_door_adjacency_inspector'
require_relative 'modeling_edge_inspector'

tag_catalog_api = %i[catalog_error? parse_tag valid_tag?]
unless tag_catalog_api.all? { |method_name| SeoulSpaceVerify::RmModelingTagCatalog.method_defined?(method_name) }
  previous_verbose = $VERBOSE
  begin
    $VERBOSE = nil
    load File.join(__dir__, 'rm_modeling_tag_catalog.rb')
  ensure
    $VERBOSE = previous_verbose
  end
end

module SeoulSpaceVerify
  class ModelingInspector
    MAX_DETAILS_PER_RULE = 200
    MAX_COMPONENT_PLACEMENTS = 25
    TAG_FORMAT_PATTERN = /\A(?<floor>[FB]\d{2}[FB]\d{2})_(?<major>[A-Z0-9]+)_(?<minor>[A-Z0-9]+(?:_[A-Z0-9]+)*)\z/i.freeze

    class InspectionSession
      RM_KIND_LABELS = {
        other: '기타공간 RM',
        door: '문 RM',
        window: '창문 RM',
        stair: '계단 RM'
      }.freeze

      attr_reader :solid_count, :overlap_pair_count,
                  :rm_modeling_overlap_pair_count, :total_steps

      def initialize(
        inspector,
        root,
        contexts,
        tag_contexts,
        overlap_pairs,
        rm_modeling_pairs_by_kind,
        door_adjacency_entries,
        enabled_rule_ids,
        on_finish = nil
      )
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
        @rm_modeling_overlap_pair_count = rm_modeling_pairs_by_kind.values.sum(&:length)
        @steps = []
        @steps << {
          rule_id: :solid_leaf,
          rule_current: 1,
          rule_total: 1,
          label: 'Solid여부 확인',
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
        @steps << {
          rule_id: :tag,
          rule_current: 1,
          rule_total: 1,
          label: '태그 확인',
          publish: true,
          action: -> { inspector.send(:inspect_tag_contexts, tag_contexts) }
        } if enabled_rule_ids.include?(:tag)
        @steps.concat(door_adjacency_steps(door_adjacency_entries)) if enabled_rule_ids.include?(:door_contact)
        @steps.concat(reversed_steps) if enabled_rule_ids.include?(:reversed_face)
        @steps.concat(overlap_steps) if enabled_rule_ids.include?(:solid_overlap)
        if enabled_rule_ids.include?(:rm_modeling_overlap)
          @steps.concat(rm_modeling_overlap_steps(rm_modeling_pairs_by_kind))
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
        rule[:status] = 'completed' if step[:rule_current] >= step[:rule_total]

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
        return cancelled_payload if @cancelled

        @cancelled = true
        @inspector.send(:cancel_incomplete_rules)
        finish
        cancelled_payload
      end

      private

      def reversed_step(context, index, count)
        {
          rule_id: :reversed_face,
          rule_current: index + 1,
          rule_total: count,
          label: "Face 방향 검사 #{index + 1} / #{count} Solid",
          publish: index == count - 1,
          action: -> { @inspector.send(:inspect_reversed_context, context) }
        }
      end

      def empty_reversed_step
        {
          rule_id: :reversed_face,
          rule_current: 1,
          rule_total: 1,
          label: 'Face 방향 검사 0 / 0 Solid',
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

      def rm_modeling_overlap_steps(pairs_by_kind)
        steps = RmModelingTagCatalog::RM_KIND_ORDER.flat_map do |kind|
          pairs = Array(pairs_by_kind[kind])
          entries = pairs.empty? ? [nil] : pairs
          entries.each_with_index.map do |pair, index|
            last_in_kind = index == entries.length - 1
            {
              rule_id: :rm_modeling_overlap,
              kind: kind,
              label: "#{RM_KIND_LABELS.fetch(kind)} 검사 #{pairs.empty? ? 0 : index + 1} / #{pairs.length} Pair",
              publish: false,
              action: lambda {
                @inspector.send(:inspect_rm_modeling_overlap_pair, pair, kind) if pair
                @inspector.send(:finish_rm_modeling_category, kind) if last_in_kind
              }
            }
          end
        end
        total = steps.length
        steps.each_with_index do |step, index|
          step[:rule_current] = index + 1
          step[:rule_total] = total
        end
        steps.last[:publish] = true unless steps.empty?
        steps
      end

      def door_adjacency_steps(entries)
        entries = Array(entries)
        source = entries.empty? ? [nil] : entries
        source.each_with_index.map do |entry, index|
          {
            rule_id: :door_contact,
            rule_current: index + 1,
            rule_total: source.length,
            label: "Door 검사 #{entries.empty? ? 0 : index + 1} / #{entries.length}",
            publish: index == source.length - 1,
            action: -> { @inspector.send(:inspect_door_contact, entry) if entry }
          }
        end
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
        title: 'Solid여부 확인',
        description: ''
      },
      material: {
        title: '재질 검사',
        description: 'Face와 Group에 적용된 재질 확인'
      },
      edge: {
        title: 'Edge 검사',
        description: 'Material, Soft Edge, 불필요 Edge 확인'
      },
      tag: {
        title: '태그 확인',
        description: ''
      },
      door_contact: {
        title: 'Door 검사',
        description: 'Door가 접하는 RM 개수 확인'
      },
      reversed_face: {
        title: 'Face 방향 검사',
        description: 'Reversed Face 확인'
      },
      solid_overlap: {
        title: 'Solid 겹침 검사',
        description: ''
      },
      rm_modeling_overlap: {
        title: 'Modeling과 겹침 검사',
        description: 'RM과 모델링간의 검사'
      }
    }.freeze

    SOLID_GROUP_CHECK_DEFINITIONS = {
      non_solid_leaf: {
        title: 'Non-Solid',
        description: '말단 Group이 Solid Group이 아닌 경우를 확인합니다.'
      },
      component: {
        title: 'Component Instance 존재',
        description: 'Group 계층에 포함된 Component Instance를 확인합니다.',
        severity: 'warning'
      },
      raw_geometry: {
        title: 'Raw-Geometry (Edge, Face)',
        description: '하위 Group이 있는 계층에 직접 포함된 Edge와 Face를 확인합니다.'
      }
    }.freeze

    COMMON_MATERIAL_CHECK_DEFINITIONS = {
      unpainted_front_face: {
        title: '앞면 재질 누락',
        description: '상위 Group에서도 상속받을 재질이 없는 앞면을 확인합니다.'
      },
      group_material: {
        title: 'Group Material',
        description: 'Group단위에 적용된 재질을 Face단위로 상속합니다.'
      }
    }.freeze

    MATERIAL_MODE_CHECK_DEFINITIONS = {
      modeling: {
        back_face_material: {
          title: '뒷면 재질',
          description: '불투명한 앞면의 뒷면 재질을 확인합니다.'
        }
      },
      rm: {
        missing_back_face_material: {
          title: '뒷면 재질 누락',
          description: '뒷면에 재질이 지정되지 않은 Face를 확인합니다.'
        }
      }
    }.freeze

    EDGE_CHECK_DEFINITIONS = {
      edge_material: {
        title: 'Edge Material',
        description: 'Edge 단위에 적용된 Material을 확인합니다.',
        show_details: false
      },
      soft_edge: {
        title: 'Soft Edge',
        description: '재질 또는 Texture Mapping 경계 역할을 하는 coplanar Edge에 Soft가 적용되어 있는지 확인합니다.',
        show_details: false
      },
      unnecessary_edge: {
        title: '불필요 Edge',
        description: '동일한 재질과 동등한 Texture Mapping을 가진 coplanar Face 사이의 불필요한 Edge를 확인합니다.',
        show_details: false
      }
    }.freeze

    TAG_CHECK_DEFINITIONS = {
      tag_catalog_error: {
        title: '태그 카탈로그 오류',
        description: 'tag_catalog.json 파일을 읽고 해석할 수 있는지 확인합니다.'
      },
      tag_invalid: {
        title: '유효하지 않은 태그',
        description: '태그 형식과 선택한 공간 구분의 카탈로그 유효성을 확인합니다.'
      },
      tag_location: {
        title: '태그 위치 오류',
        description: '태그가 권장 분류 Group 또는 바로 아래 세부 Group에 적용되었는지 확인합니다.'
      },
      tag_conflict: {
        title: '태그 충돌',
        description: '권장 위치의 태그와 하위 Group 태그가 서로 일치하는지 확인합니다.'
      },
      tag_missing: {
        title: '태그 누락',
        description: '권장 위치 또는 허용된 하위 위치에 태그가 지정되어 있는지 확인합니다.'
      },
      tag_merge_available: {
        title: '태그 병합 가능',
        description: '하위 Group의 동일한 태그를 권장 위치로 병합할 수 있습니다.',
        severity: 'warning'
      }
    }.freeze

    def initialize(
      face_orientation_inspector = FaceOrientationInspector.new,
      solid_overlap_inspector = SolidOverlapInspector.new,
      tag_catalog_provider = nil,
      rm_door_adjacency_inspector = RmDoorAdjacencyInspector.new,
      modeling_edge_inspector = ModelingEdgeInspector.new
    )
      @face_orientation_inspector = face_orientation_inspector
      @solid_overlap_inspector = solid_overlap_inspector
      @tag_catalog_provider = tag_catalog_provider || -> { RmModelingTagCatalog.load }
      @rm_door_adjacency_inspector = rm_door_adjacency_inspector
      @modeling_edge_inspector = modeling_edge_inspector
    end

    def inspect(
      root,
      ancestor_path = [],
      enabled_rule_ids = nil,
      inspection_type = 'modeling',
      overlap_scope = 'all',
      reference_root = nil,
      reference_ancestor_path = [],
      building_type = 'subway'
    )
      session = begin_inspection(
        root,
        ancestor_path,
        enabled_rule_ids,
        inspection_type,
        overlap_scope,
        reference_root,
        reference_ancestor_path,
        building_type
      )
      session.advance until session.complete?
      inspection_result(root)
    end

    def begin_inspection(
      root,
      ancestor_path = [],
      enabled_rule_ids = nil,
      inspection_type = 'modeling',
      overlap_scope = 'all',
      reference_root = nil,
      reference_ancestor_path = [],
      building_type = 'subway'
    )
      @inspection_type = inspection_type.to_s == 'rm' ? 'rm' : 'modeling'
      @overlap_scope = overlap_scope.to_s == 'visible' ? 'visible' : 'all'
      @active_rule_ids = normalize_rule_ids(enabled_rule_ids)
      @rules = build_rules
      @material_transparency = MaterialTransparencyCache.new
      @modeling_edge_inspector.reset if @modeling_edge_inspector.respond_to?(:reset)
      @overlap_geometry_cache = {}
      @grouped_issue_items = {}
      @component_definition_issue_items = {}
      @overlap_geometry_cache_by_type ||= {}
      @overlap_geometry_cache_by_type[@inspection_type] = @overlap_geometry_cache
      @overlap_parent_transformation = path_transformation(ancestor_path)
      @overlap_session_started = false
      @overlap_session_contexts = []
      @rm_modeling_pairs_by_kind = empty_rm_modeling_pairs
      contexts = []
      @overlap_target_entities = parent_entities(root)
      collect_group_contexts(
        root,
        [entity_name(root)],
        Array(ancestor_path) + [root],
        nil,
        entity_transformation(root),
        contexts,
        Array(ancestor_path).all? { |entity| entity_visible_state?(entity) },
        nil
      )
      tag_contexts = contexts
      if @active_rule_ids.include?(:tag)
        tag_contexts = []
        collect_tag_contexts(
          root,
          [entity_name(root)],
          Array(ancestor_path) + [root],
          tag_contexts,
          nil,
          nil
        )
      end
      catalog = nil
      if (@active_rule_ids & %i[tag rm_modeling_overlap door_contact]).any?
        catalog = @tag_catalog_provider.call
        @tag_catalog = catalog
        @building_type = catalog.normalize_building_type(building_type)
      end
      door_adjacency_entries = if @active_rule_ids.include?(:door_contact)
                                 raise ArgumentError, 'Door 검사에는 RM 검사가 필요합니다.' unless rm_inspection?

                                 @rm_door_adjacency_inspector.prepare(
                                   contexts,
                                   catalog: catalog,
                                   building_type: @building_type
                                 )
                               else
                                 []
                               end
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
      if @active_rule_ids.include?(:rm_modeling_overlap)
        raise ArgumentError, 'Modeling과 겹침 검사에는 RM 검사가 필요합니다.' unless rm_inspection?
        raise ArgumentError, 'Modeling Group을 지정하세요.' unless reference_root

        reference_contexts = []
        collect_group_contexts(
          reference_root,
          [entity_name(reference_root)],
          Array(reference_ancestor_path) + [reference_root],
          nil,
          entity_transformation(reference_root),
          reference_contexts,
          Array(reference_ancestor_path).all? { |entity| entity_visible_state?(entity) },
          nil
        )
        scoped_rm_contexts = scoped_overlap_contexts(contexts)
        scoped_modeling_contexts = scoped_overlap_contexts(reference_contexts)
        rm_contexts_by_kind = empty_rm_modeling_pairs
        scoped_rm_contexts.each do |context|
          next unless context[:leaf] && context[:solid]

          kind = catalog.rm_kind(context[:effective_tag_name], building_type: @building_type)
          rm_contexts_by_kind[kind] << context if kind
        end
        modeling_contexts = scoped_modeling_contexts.select do |context|
          next false unless context[:leaf] && context[:solid]

          obstacle_kind = catalog.modeling_kind(
            context[:effective_tag_name],
            building_type: @building_type
          )
          context[:rm_modeling_obstacle_kind] = obstacle_kind if obstacle_kind
          !obstacle_kind.nil?
        end
        RmModelingTagCatalog::RM_KIND_ORDER.each do |kind|
          @rm_modeling_pairs_by_kind[kind] = @solid_overlap_inspector.candidate_cross_pairs(
            rm_contexts_by_kind[kind],
            modeling_contexts
          )
        end
      end
      candidate_contexts = overlap_pairs.flatten + @rm_modeling_pairs_by_kind.values.flatten
      @overlap_session_contexts = candidate_contexts.compact.uniq.select do |context|
        context[:leaf] && context[:solid]
      end
      InspectionSession.new(
        self,
        root,
        contexts,
        tag_contexts,
        overlap_pairs,
        @rm_modeling_pairs_by_kind,
        door_adjacency_entries,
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

    def disable_all_soft_edges(root)
      seen_definitions = {}
      disable_soft_edges_in_group(root, nil) +
        disable_soft_edges_in_component_definitions(root, nil, seen_definitions)
    end

    def remove_all_unnecessary_edges(root)
      seen_definitions = {}
      remove_unnecessary_edges_in_group(root, nil) +
        remove_unnecessary_edges_in_component_definitions(root, nil, seen_definitions)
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

    def disable_soft_edges_in_group(group, inherited_material)
      effective_material = material?(group) ? group.material : inherited_material
      entities = group.entities.to_a
      child_groups = entities.select { |entity| entity_type(entity) == 'Group' }

      unless child_groups.empty?
        return child_groups.sum { |child| disable_soft_edges_in_group(child, effective_material) }
      end
      return 0 unless solid?(group)

      count = 0
      entities.each do |entity|
        next unless entity_type(entity) == 'Edge'
        next unless @modeling_edge_inspector.classification(entity, effective_material) == :soft_edge
        raise 'Soft Edge 설정을 변경할 수 없습니다.' unless entity.respond_to?(:soft=)

        entity.soft = false
        count += 1
      end
      count
    end

    def remove_unnecessary_edges_in_group(group, inherited_material)
      effective_material = material?(group) ? group.material : inherited_material
      entities = group.entities
      entity_snapshot = entities.to_a
      child_groups = entity_snapshot.select { |entity| entity_type(entity) == 'Group' }

      unless child_groups.empty?
        return child_groups.sum { |child| remove_unnecessary_edges_in_group(child, effective_material) }
      end
      return 0 unless solid?(group)

      unnecessary_edges = entity_snapshot.select do |entity|
        entity_type(entity) == 'Edge' &&
          @modeling_edge_inspector.classification(entity, effective_material) == :unnecessary_edge
      end

      unless unnecessary_edges.empty?
        raise '불필요 Edge를 일괄 제거할 수 없습니다.' unless entities.respond_to?(:erase_entities)

        entities.erase_entities(unnecessary_edges)
      end

      unnecessary_edges.length
    end

    def disable_soft_edges_in_component_definitions(root, inherited_material, seen_definitions)
      count = 0
      each_unique_solid_component_definition(
        root,
        inherited_material,
        seen_definitions
      ) do |_instance, _definition, entities, effective_material, _path|
        entities.each do |entity|
          next unless entity_type(entity) == 'Edge'
          next unless @modeling_edge_inspector.classification(entity, effective_material) == :soft_edge
          raise 'Soft Edge 설정을 변경할 수 없습니다.' unless entity.respond_to?(:soft=)

          entity.soft = false
          count += 1
        end
      end
      count
    end

    def remove_unnecessary_edges_in_component_definitions(root, inherited_material, seen_definitions)
      count = 0
      each_unique_solid_component_definition(
        root,
        inherited_material,
        seen_definitions
      ) do |_instance, _definition, entities, effective_material, _path|
        unnecessary_edges = entities.select do |entity|
          entity_type(entity) == 'Edge' &&
            @modeling_edge_inspector.classification(entity, effective_material) == :unnecessary_edge
        end
        next if unnecessary_edges.empty?

        raise '불필요 Edge를 일괄 제거할 수 없습니다.' unless entities.respond_to?(:erase_entities)

        entities.erase_entities(unnecessary_edges)
        count += unnecessary_edges.length
      end
      count
    end

    def each_unique_solid_component_definition(root, inherited_material = nil, seen_definitions = {}, &block)
      return unless root&.respond_to?(:entities)

      effective_material = material?(root) ? root.material : inherited_material
      traverse_component_definitions(
        root.entities.to_a,
        effective_material,
        [entity_name(root)],
        seen_definitions,
        &block
      )
    end

    def traverse_component_definitions(entities, inherited_material, path, seen_definitions, &block)
      Array(entities).each do |entity|
        case entity_type(entity)
        when 'Group'
          next unless entity.respond_to?(:entities)

          effective_material = material?(entity) ? entity.material : inherited_material
          traverse_component_definitions(
            entity.entities.to_a,
            effective_material,
            path + [entity_name(entity)],
            seen_definitions,
            &block
          )
        when 'ComponentInstance'
          definition = component_definition(entity)
          next unless definition&.respond_to?(:entities)

          definition_key = component_definition_key(definition, entity)
          next if seen_definitions[definition_key]

          seen_definitions[definition_key] = true
          effective_material = material?(entity) ? entity.material : inherited_material
          definition_entities = definition.entities.to_a
          component_path = path + [component_definition_name(definition, entity)]

          if solid?(entity)
            yield(
              entity,
              definition,
              definition_entities,
              effective_material,
              component_path
            )
          end

          traverse_component_definitions(
            definition_entities,
            effective_material,
            component_path,
            seen_definitions,
            &block
          )
        end
      end
    end

    def build_rules
      rules = RULE_DEFINITIONS.each_with_object({}) do |(key, definition), memo|
        memo[key] = {
          id: key.to_s,
          title: definition[:title],
          description: definition[:description],
          status: 'pending',
          count: 0,
          truncated: false,
          show_details: definition.fetch(:show_details, true),
          entity_ids: [],
          items: []
        }
      end

      rules[:material][:description] =
        '앞면 재질 누락과 Group Material, 뒷면 재질 상태를 확인합니다.'

      rules[:solid_leaf][:checks] = SOLID_GROUP_CHECK_DEFINITIONS.map do |key, definition|
        {
          id: key.to_s,
          title: definition[:title],
          description: definition[:description],
          severity: definition.fetch(:severity, 'error'),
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

      rules[:tag][:checks] = TAG_CHECK_DEFINITIONS.map do |key, definition|
        {
          id: key.to_s,
          title: definition[:title],
          description: definition[:description],
          severity: definition.fetch(:severity, 'error'),
          count: 0,
          truncated: false,
          show_details: true,
          entity_ids: [],
          items: []
        }
      end

      rules[:rm_modeling_overlap][:severity_groups] = [
        {
          id: 'rm_modeling_overlap_error',
          title: 'Modeling과 겹침 검사 · Error',
          description: '허용되지 않은 RM과 Modeling Solid의 체적 겹침입니다.',
          severity: 'error',
          count: 0,
          truncated: false,
          show_details: true,
          items: []
        },
        {
          id: 'rm_modeling_overlap_warning',
          title: 'Modeling과 겹침 검사 · Warning',
          description: '기타공간·계단 RM과 구조/창문(IS_WD)의 체적 겹침입니다.',
          severity: 'warning',
          count: 0,
          truncated: false,
          show_details: true,
          items: []
        }
      ]

      rules[:door_contact][:checks] = [
        {
          id: 'door_contact_count',
          title: 'Door 접촉 RM 개수',
          description: '',
          severity: 'warning',
          count: 0,
          truncated: false,
          show_details: true,
          entity_ids: [],
          items: []
        }
      ]

      rules
    end

    def normalize_rule_ids(rule_ids)
      available_rule_ids = RULE_DEFINITIONS.keys
      rm_only_rule_ids = %i[rm_modeling_overlap door_contact]
      available_rule_ids -= rm_only_rule_ids unless rm_inspection?
      return available_rule_ids - [:rm_modeling_overlap] if rule_ids.nil?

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
      ancestors_visible,
      inherited_tag_name,
      parent_context = nil
    )
      visible = ancestors_visible && entity_visible_state?(group)
      effective_material = material?(group) ? group.material : inherited_material
      direct_tag_name = entity_tag_name(group)
      effective_tag_name = direct_tag_name.empty? ? inherited_tag_name.to_s : direct_tag_name
      entities = group.entities.to_a
      child_groups = entities.select { |entity| entity_type(entity) == 'Group' }
      leaf = child_groups.empty?
      context = {
        group: group,
        path: path,
        instance_path: instance_path,
        parent: parent_context,
        depth: path.length - 1,
        inherited_material: inherited_material,
        effective_material: effective_material,
        entities: entities,
        leaf: leaf,
        solid: leaf && solid?(group),
        visible: visible,
        transformation: transformation,
        direct_tag_name: direct_tag_name,
        effective_tag_name: effective_tag_name
      }
      contexts << context
      child_groups.each do |child|
        collect_group_contexts(
          child,
          path + [entity_name(child)],
          instance_path + [child],
          effective_material,
          compose_transformation(transformation, entity_transformation(child)),
          contexts,
          visible,
          effective_tag_name,
          context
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

    def inspect_rm_modeling_overlap_pair(pair, kind)
      prepare_overlap_session
      rm_context, modeling_context = pair
      result = @solid_overlap_inspector.inspect_pair(
        rm_context,
        modeling_context,
        @overlap_target_entities,
        @overlap_parent_transformation
      )
      if result[:ok] && result[:overlap]
        disposition = rm_modeling_overlap_disposition(
          kind,
          modeling_context[:rm_modeling_obstacle_kind]
        )
        return if disposition == :normal

        displayed = add_rm_modeling_overlap_issue(
          rm_context,
          modeling_context,
          kind,
          disposition,
          result
        )
        cache_overlap_geometry(rm_context, modeling_context, result[:overlay_geometry]) if displayed
      elsif !result[:ok]
        add_rm_modeling_overlap_failure(rm_context, modeling_context, kind, result[:message])
      end
    end

    def inspect_door_contact(entry)
      contact_count = @rm_door_adjacency_inspector.adjacent_count(entry)
      return if contact_count == 2

      context = entry[:context]
      group = context[:group]
      add_issue(
        :door_contact,
        'door_contact_count',
        group,
        context[:path],
        "Door(#{entity_name(group)})가 RM #{contact_count}개와 접하고 있습니다.",
        focus_path: context[:instance_path],
        display_path: context[:path].join(' / ')
      )
    end

    def finish_rm_modeling_category(kind)
      return unless @overlap_session_started
      return unless @solid_overlap_inspector.respond_to?(:release_contexts)

      contexts = Array(@rm_modeling_pairs_by_kind[kind]).flatten.compact.uniq
      @solid_overlap_inspector.release_contexts(contexts)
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
        :solid_overlap,
        'solid_overlap',
        first,
        second,
        format('두 Solid Group이 약 %.3f mm³ 겹칩니다.', volume)
      )
    end

    def add_overlap_failure(first, second, message)
      add_pair_issue(
        :solid_overlap,
        'solid_overlap_check_failed',
        first,
        second,
        "Solid 교차 검사를 완료하지 못했습니다: #{message}"
      )
    end

    def add_rm_modeling_overlap_issue(rm_context, modeling_context, kind, severity, result)
      volume = result[:volume_mm3].to_f
      label = InspectionSession::RM_KIND_LABELS.fetch(kind)
      modeling_label = rm_modeling_obstacle_label(modeling_context[:rm_modeling_obstacle_kind])
      add_pair_issue(
        :rm_modeling_overlap,
        "rm_modeling_overlap_#{severity}",
        rm_context,
        modeling_context,
        format('%s Solid가 %s Modeling Solid와 약 %.3f mm³ 겹칩니다.', label, modeling_label, volume),
        severity: severity
      )
    end

    def add_rm_modeling_overlap_failure(rm_context, modeling_context, kind, message)
      label = InspectionSession::RM_KIND_LABELS.fetch(kind)
      add_pair_issue(
        :rm_modeling_overlap,
        'rm_modeling_overlap_check_failed',
        rm_context,
        modeling_context,
        "#{label}과 Modeling의 교차 검사를 완료하지 못했습니다: #{message}",
        severity: :error
      )
    end

    def add_pair_issue(rule_id, code, first, second, message, severity: nil)
      rule = @rules.fetch(rule_id)
      rule[:count] += 1
      severity_group = Array(rule[:severity_groups]).find do |group|
        group[:severity] == severity.to_s
      end
      severity_group[:count] += 1 if severity_group
      if rule[:items].length >= MAX_DETAILS_PER_RULE
        rule[:truncated] = true
        severity_group[:truncated] = true if severity_group
        return false
      end

      first_group = first[:group]
      second_group = second[:group]
      item = {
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
      rule[:items] << item
      severity_group[:items] << item if severity_group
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
        next unless context[:leaf] && context[:solid]

        inspect_edge_entities(
          context[:entities],
          context[:effective_material],
          context[:path]
        )
      end

      root_context = contexts.find { |context| context[:depth].zero? } || contexts.first
      return unless root_context

      each_unique_solid_component_definition(
        root_context[:group],
        root_context[:inherited_material]
      ) do |_instance, _definition, entities, effective_material, path|
        inspect_edge_entities(entities, effective_material, path)
      end
    end

    def inspect_edge_entities(entities, effective_material, path)
      Array(entities).each do |entity|
        next unless entity_type(entity) == 'Edge'

        add_issue(
          :edge,
          'edge_material',
          entity,
          path,
          'Edge 단위에 Material이 적용되어 있습니다.'
        ) if material?(entity)

        classification = @modeling_edge_inspector.classification(
          entity,
          effective_material
        )
        case classification
        when :soft_edge
          add_issue(
            :edge,
            'soft_edge',
            entity,
            path,
            '재질 또는 Texture Mapping 경계 Edge에 Soft가 적용되어 있습니다.'
          )
        when :unnecessary_edge
          add_issue(
            :edge,
            'unnecessary_edge',
            entity,
            path,
            '동일한 재질과 동등한 Texture Mapping 사이에 불필요한 Edge가 있습니다.'
          )
        end
      end
    end

    def collect_tag_contexts(
      container,
      path,
      instance_path,
      contexts,
      inherited_tag_name,
      parent_context
    )
      direct_tag_name = entity_tag_name(container)
      effective_tag_name = direct_tag_name.empty? ? inherited_tag_name.to_s : direct_tag_name
      entities = tag_container_entities(container)
      context = {
        group: container,
        path: path,
        instance_path: instance_path,
        parent: parent_context,
        depth: path.length - 1,
        direct_tag_name: direct_tag_name,
        effective_tag_name: effective_tag_name
      }
      contexts << context
      entities.select { |entity| tag_container?(entity) }.each do |child|
        collect_tag_contexts(
          child,
          path + [tag_container_name(child)],
          instance_path + [child],
          contexts,
          effective_tag_name,
          context
        )
      end
    end

    def tag_container?(entity)
      %w[Group ComponentInstance].include?(entity_type(entity))
    end

    def tag_container_entities(entity)
      return entity.entities.to_a if entity_type(entity) == 'Group' && entity.respond_to?(:entities)

      if entity_type(entity) == 'ComponentInstance' && entity.respond_to?(:definition)
        definition = entity.definition
        return definition.entities.to_a if definition&.respond_to?(:entities)
      end
      []
    rescue StandardError
      []
    end

    def tag_container_name(entity)
      return entity_name(entity) unless entity_type(entity) == 'ComponentInstance'

      definition = component_definition(entity)
      name = entity.name.to_s.strip if entity.respond_to?(:name)
      name.nil? || name.empty? ? component_definition_name(definition, entity) : name
    end

    def inspect_tag_contexts(contexts)
      catalog = @tag_catalog
      @tag_merge_issues = {}
      root_context = contexts.find { |context| context[:depth].zero? } || contexts.first
      catalog_error = if catalog&.respond_to?(:catalog_error?)
                        catalog.catalog_error?
                      elsif catalog&.respond_to?(:source)
                        catalog.source.to_s == 'invalid'
                      else
                        false
                      end
      if !catalog || catalog_error
        message = catalog.respond_to?(:error) ? catalog.error.to_s.strip : ''
        message = 'tag_catalog.json 파일을 읽을 수 없습니다.' if message.empty?
        add_tag_issue(
          'tag_catalog_error',
          root_context,
          "tag_catalog.json 오류: #{message}"
        ) if root_context
        return
      end

      index_tag_badges(contexts)
      contexts.each { |context| validate_context_tag(context, catalog) }
      index_tag_badges(contexts)
      inspect_recursive_tag_merges(contexts)
      contexts.each { |context| inspect_tag_location(context) }

      contexts.select { |context| context[:depth] == 1 }.each do |floor_context|
        next unless children_of(floor_context, contexts).empty?

        add_tag_issue(
          'tag_missing',
          floor_context,
          '층 Group 아래에 태그를 적용할 분류 Group이 없습니다.'
        )
      end

      depth_two_contexts = contexts.select { |context| context[:depth] == 2 }
      fire_containers = if rm_inspection?
                          []
                        else
                          depth_two_contexts.select do |context|
                            context.dig(:parsed_tag, :classification1) == 'FF' ||
                              descendants_of(context, contexts).any? do |descendant|
                                descendant.dig(:parsed_tag, :classification1) == 'FF'
                              end
                          end
                        end

      depth_two_contexts.each do |context|
        if fire_containers.include?(context)
          inspect_fire_poi_container(context, contexts)
        else
          inspect_tag_family(context, children_of(context, contexts), '분류 Group')
        end
      end
    end

    def validate_context_tag(context, catalog)
      tag_name = context[:direct_tag_name].to_s
      return if tag_name.empty?

      parsed = if catalog.respond_to?(:parse_tag)
                 catalog.parse_tag(tag_name)
               else
                 parse_tag_name(tag_name)
               end
      context[:parsed_tag] = parsed
      unless parsed
        add_tag_issue(
          'tag_invalid',
          context,
          "태그 '#{tag_name}'가 층층_분류1_분류2 형식과 맞지 않습니다."
        )
        return
      end

      if catalog.respond_to?(:valid_tag?) &&
         !catalog.valid_tag?(tag_name, building_type: @building_type)
        add_tag_issue(
          'tag_invalid',
          context,
          "태그 '#{tag_name}'가 #{building_type_label} tag_catalog.json에 없습니다."
        )
        return
      end

      context[:validated_tag] = parsed
    end

    def parse_tag_name(tag_name)
      match = TAG_FORMAT_PATTERN.match(tag_name.to_s.strip)
      return nil unless match

      floor = match[:floor].upcase
      major = match[:major].upcase
      minor = match[:minor].upcase
      {
        floor: floor,
        classification1: major,
        classification2: minor,
        code: "#{major}_#{minor}",
        normalized: "#{floor}_#{major}_#{minor}"
      }
    end

    def index_tag_badges(contexts)
      @tag_badges_by_name = {}
      contexts.each do |context|
        direct_name = context[:direct_tag_name].to_s
        next if direct_name.empty?

        color = entity_tag_color(context[:group])
        @tag_badges_by_name[direct_name] = { name: direct_name, color: color }
        normalized_name = normalized_validated_tag(context)
        next if normalized_name.nil? || normalized_name.empty?

        @tag_badges_by_name[normalized_name] = { name: normalized_name, color: color }
      end
    end

    def entity_tag_color(entity)
      layer = entity.layer if entity.respond_to?(:layer)
      color = layer.color if layer&.respond_to?(:color)
      return 'rgb(96,96,96)' unless color

      channels = %i[red green blue].map do |channel|
        value = color.public_send(channel) if color.respond_to?(channel)
        [[value.to_i, 0].max, 255].min
      end
      "rgb(#{channels.join(',')})"
    rescue StandardError
      'rgb(96,96,96)'
    end

    def tag_badges_for_message(message)
      return [] unless @tag_badges_by_name

      @tag_badges_by_name.each_with_object([]) do |(name, badge), badges|
        badges << badge if message.include?(name)
      end.uniq { |badge| badge[:name] }
    end

    def inspect_tag_location(context)
      if context[:depth] <= 1 && !context[:direct_tag_name].to_s.empty?
        add_tag_issue(
          'tag_location',
          context,
          "#{context[:depth].zero? ? '검사 대상' : '층'} Group에는 태그를 적용하면 안 됩니다."
        )
        return
      end

      parsed = context[:validated_tag]
      return unless parsed

      fire_poi = !rm_inspection? && parsed[:classification1] == 'FF'
      allowed_depths = fire_poi ? [3, 4] : [2, 3]
      return if allowed_depths.include?(context[:depth])
      return if @mergeable_tag_context_ids&.include?(entity_identifier(context[:group]).to_s)

      add_tag_issue(
        'tag_location',
        context,
        if fire_poi
          "소방 POI 태그 '#{parsed[:normalized]}'가 허용되지 않는 위치에 적용되어 있습니다. " \
            '시설 분류 Group 또는 바로 아래 세부 Group에 적용하세요.'
        else
          "태그 '#{parsed[:normalized]}'가 허용되지 않는 위치에 적용되어 있습니다. " \
            '분류 Group 또는 바로 아래 세부 Group에 적용하세요.'
        end
      )
    end

    def inspect_fire_poi_container(container, contexts)
      container_tag = container[:validated_tag]
      if !container[:direct_tag_name].to_s.empty? &&
         container_tag&.fetch(:classification1, nil) != 'FF'
        add_tag_issue(
          'tag_location',
          container,
          '소방 POI Group에는 태그를 적용하지 마세요. 태그는 그 아래 시설 분류 Group에 적용하세요.'
        )
      end

      children_of(container, contexts).each do |category|
        family = [category] + children_of(category, contexts)
        non_fire_tag = family.find do |context|
          parsed = context[:validated_tag]
          parsed && parsed[:classification1] != 'FF'
        end
        if non_fire_tag
          add_tag_issue(
            'tag_conflict',
            non_fire_tag,
            "소방 POI 계층에 FF가 아닌 태그 '#{non_fire_tag[:validated_tag][:normalized]}'가 적용되어 있습니다."
          )
          next
        end

        inspect_tag_family(category, children_of(category, contexts), '시설 분류 Group')
      end
    end

    def inspect_tag_family(parent, children, recommended_group_label)
      parent_tag = normalized_validated_tag(parent)
      child_tags = children.filter_map { |child| normalized_validated_tag(child) }

      # An invalid parent tag has already been reported by validate_context_tag.
      # It cannot be used as the authoritative family tag, but invalid children
      # must not suppress conflict checks for the remaining valid siblings.
      return if !parent[:direct_tag_name].to_s.empty? && parent_tag.nil?

      if parent_tag
        conflicting_children = children.select do |child|
          child_tag = normalized_validated_tag(child)
          child_tag && child_tag != parent_tag
        end
        if conflicting_children.any?
          conflicting_tags = conflicting_children.filter_map do |child|
            normalized_validated_tag(child)
          end.uniq
          add_tag_issue(
            'tag_conflict',
            parent,
            "권장 위치 태그 '#{parent_tag}'와 하위 Group 태그 #{conflicting_tags.map { |tag| "'#{tag}'" }.join(', ')}가 다릅니다."
          )
        end
        return
      end

      if children.empty? || child_tags.empty?
        add_tag_issue(
          'tag_missing',
          parent,
          "권장 위치인 #{recommended_group_label}에 태그가 없습니다."
        )
        return
      end

      untagged_children = children.select { |child| child[:direct_tag_name].to_s.empty? }
      if untagged_children.any?
        add_tag_issue(
          'tag_missing',
          parent,
          '일부 하위 Group에만 태그가 적용되어 있어 태그 구성이 불완전합니다.'
        )
        return
      end

      unique_tags = child_tags.uniq
      if unique_tags.length > 1
        children.each do |child|
          next unless normalized_validated_tag(child)

          add_tag_issue(
            'tag_conflict',
            child,
            "하위 Group의 태그가 서로 다릅니다: #{unique_tags.join(', ')}"
          )
        end
        return
      end

      return if children.any? do |child|
        !child[:direct_tag_name].to_s.empty? && child[:validated_tag].nil?
      end
    end

    def inspect_recursive_tag_merges(contexts)
      children_by_parent = contexts.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |context, index|
        parent = context[:parent]
        index[parent.object_id] << context if parent
      end
      candidates = contexts.filter_map do |context|
        tag_merge_candidate(context, children_by_parent[context.object_id])
      end
      candidates_by_context = candidates.to_h do |candidate|
        [candidate[:context].object_id, candidate]
      end
      candidates.reject! do |candidate|
        merge_candidate_covered?(candidate, candidates_by_context)
      end

      @mergeable_tag_context_ids = {}
      candidates.each do |entry|
        mark_mergeable_tag_contexts(entry, children_by_parent)
        add_tag_merge_issue(
          entry[:context],
          entry[:tag_name],
          "하위 Group 계층의 공통 태그 '#{entry[:tag_name]}'를 상위 Group으로 정리할 수 있습니다."
        )
      end
    end

    def tag_merge_candidate(context, children)
      return if context[:depth] < 2 || children.empty?
      return if !context[:direct_tag_name].to_s.empty? && context[:validated_tag].nil?

      tagged_children = children.reject { |child| child[:direct_tag_name].to_s.empty? }
      return if tagged_children.empty?
      return if tagged_children.any? { |child| child[:validated_tag].nil? }

      child_tags = tagged_children.map { |child| normalized_validated_tag(child) }.uniq
      parent_tag = normalized_validated_tag(context)
      if parent_tag
        return unless child_tags == [parent_tag]
      else
        return unless tagged_children.length == children.length && child_tags.one?
      end

      tag_name = parent_tag || child_tags.first
      parsed_tag = context[:validated_tag] || tagged_children.first[:validated_tag]
      fire_poi = !rm_inspection? && parsed_tag[:classification1] == 'FF'
      return if context[:depth] < (fire_poi ? 3 : 2)

      { context: context, tag_name: tag_name }
    end

    def merge_candidate_covered?(candidate, candidates_by_context)
      cursor = candidate[:context]
      while cursor
        return false unless normalized_validated_tag(cursor) == candidate[:tag_name]

        cursor = cursor[:parent]
        ancestor_candidate = candidates_by_context[cursor.object_id] if cursor
        return true if ancestor_candidate && ancestor_candidate[:tag_name] == candidate[:tag_name]
      end
      false
    end

    def mark_mergeable_tag_contexts(candidate, children_by_parent)
      tag_name = candidate[:tag_name]
      children_by_parent[candidate[:context].object_id].each do |child|
        next unless normalized_validated_tag(child) == tag_name

        @mergeable_tag_context_ids[entity_identifier(child[:group]).to_s] = true
        mark_mergeable_tag_contexts(
          { context: child, tag_name: tag_name },
          children_by_parent
        )
      end
    end

    def add_tag_merge_issue(context, tag_name, message)
      key = entity_identifier(context[:group]).to_s
      return if @tag_merge_issues.key?(key)

      add_tag_issue('tag_merge_available', context, message)
      @tag_merge_issues[key] = { context: context, tag_name: tag_name }
    end

    def normalized_validated_tag(context)
      context.dig(:validated_tag, :normalized)
    end

    def children_of(parent, contexts)
      contexts.select { |context| context[:parent].equal?(parent) }
    end

    def descendants_of(parent, contexts)
      contexts.select do |context|
        ancestor = context[:parent]
        found = false
        while ancestor
          if ancestor.equal?(parent)
            found = true
            break
          end
          ancestor = ancestor[:parent]
        end
        found
      end
    end

    def building_type_label
      @building_type == 'public' ? '공공시설건물' : '지하철'
    end

    def add_tag_issue(code, context, message)
      add_issue(
        :tag,
        code,
        context[:group],
        context[:path],
        message,
        focus_path: context[:instance_path],
        display_path: context[:path].join(' / '),
        tag_badges: tag_badges_for_message(message)
      )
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
      active_rules = @active_rule_ids.map { |key| @rules.fetch(key) }
      cancelled = active_rules.any? { |rule| rule[:status] == 'cancelled' }
      active_rules.each do |rule|
        rule[:warning_count] = warning_count_for_rule(rule)
        rule[:error_count] = rule[:count].to_i - rule[:warning_count]
      end
      warning_count = active_rules.sum { |rule| rule[:warning_count] }
      error_count = current_issue_count - warning_count
      {
        ok: true,
        root: entity_summary(root),
        cancelled: cancelled,
        passed: !cancelled && error_count.zero?,
        issue_count: current_issue_count,
        error_count: error_count,
        warning_count: warning_count,
        rules: active_rules
      }
    end

    def warning_count_for_rule(rule)
      severity_group_count = Array(rule[:severity_groups]).sum do |group|
        group[:severity] == 'warning' ? group[:count].to_i : 0
      end
      check_count = Array(rule[:checks]).sum do |check|
        check[:severity] == 'warning' ? check[:count].to_i : 0
      end
      severity_group_count + check_count
    end

    def cancel_incomplete_rules
      @active_rule_ids.each do |rule_id|
        rule = @rules.fetch(rule_id)
        rule[:status] = 'cancelled' unless rule[:status] == 'completed'
      end
    end

    def rm_modeling_overlap_disposition(rm_kind, modeling_kind)
      return :normal if rm_kind == :door && modeling_kind == :door
      return :normal if rm_kind == :window && modeling_kind == :window
      return :warning if [:other, :stair].include?(rm_kind) && modeling_kind == :window

      :error
    end

    def rm_modeling_obstacle_label(kind)
      {
        structure: '구조',
        door: '구조/문',
        window: '구조/창문',
        movement: '이동시설'
      }.fetch(kind, '대상')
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
        add_grouped_entity_issue(
          :reversed_face,
          'reversed_face',
          group,
          path,
          instance_path,
          face,
          '뒤집힌 Face'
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

        inspect_back_face_material(
          entity,
          owner_group,
          owner_path,
          instance_path,
          inherited_material
        )
      end
    end

    def inspect_back_face_material(
      entity,
      owner_group,
      owner_path,
      instance_path,
      inherited_material
    )
      if rm_inspection?
        return if back_material?(entity)

        add_grouped_entity_issue(
          :material,
          'missing_back_face_material',
          owner_group,
          owner_path,
          instance_path,
          entity,
          '뒷면 재질이 누락된 Face'
        )
        return
      end

      return unless unnecessary_back_material?(entity, inherited_material)

      add_issue(
        :material,
        'back_face_material',
        entity,
        owner_path,
        '불투명한 앞면의 뒷면에 불필요한 재질이 적용되어 있습니다.',
        focus_path: instance_path
      )
    end

    def inspect_structure(entity, owner_group, owner_path, leaf, instance_path)
      type = entity_type(entity)
      return if type == 'Group'
      return if leaf && %w[Face Edge].include?(type)

      if type == 'ComponentInstance'
        add_component_definition_issue(entity, owner_path, instance_path)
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

    def add_component_definition_issue(entity, owner_path, instance_path)
      rule = @rules.fetch(:solid_leaf)
      detail_rule = detail_rule_for(rule, 'component')
      definition = component_definition(entity)
      key = component_definition_key(definition, entity)

      rule[:count] += 1
      detail_rule[:count] += 1 unless detail_rule.equal?(rule)
      entity_id = entity_identifier(entity)
      detail_rule[:entity_ids] ||= []
      detail_rule[:entity_ids] << entity_id unless detail_rule[:entity_ids].include?(entity_id)
      return if detail_rule[:show_details] == false

      unless @component_definition_issue_items.key?(key)
        if detail_rule[:items].length >= MAX_DETAILS_PER_RULE
          detail_rule[:truncated] = true
          @component_definition_issue_items[key] = nil
          return
        end

        definition_name = component_definition_name(definition, entity)
        definition_id = definition ? entity_identifier(definition) : entity_id
        @component_definition_issue_items[key] = {
          code: 'component',
          type: 'Component Definition',
          entity_id: definition_id,
          definition_name: definition_name,
          instance_count: 0,
          placements: [],
          placement_truncated: false,
          path: '',
          message: ''
        }
        detail_rule[:items] << @component_definition_issue_items[key]
      end

      item = @component_definition_issue_items[key]
      return unless item

      item[:instance_count] += 1
      if item[:placements].length < MAX_COMPONENT_PLACEMENTS
        item[:placements] << {
          entity_id: entity_id,
          path: component_issue_path(entity, definition, owner_path),
          focus_pid_path: persistent_id_path(instance_path + [entity])
        }
      else
        item[:placement_truncated] = true
      end
      item[:message] = "#{item[:definition_name]} · 총 #{item[:instance_count]}개"
      item[:path] = "배치 위치 #{item[:instance_count]}곳"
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

    def add_issue(
      rule_id,
      code,
      entity,
      owner_path,
      message,
      focus_path: nil,
      display_path: nil,
      tag_badges: nil
    )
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

      item = {
        code: code,
        type: display_type(entity_type(entity)),
        entity_id: entity_id,
        path: display_path || issue_path(entity, owner_path),
        message: message,
        focus_pid_path: persistent_id_path(focus_path)
      }
      item[:tag_badges] = tag_badges if tag_badges && !tag_badges.empty?
      detail_rule[:items] << item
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

    def component_definition(entity)
      entity.definition if entity.respond_to?(:definition)
    rescue StandardError
      nil
    end

    def component_definition_key(definition, entity)
      if definition
        if definition.respond_to?(:persistent_id)
          persistent_id = definition.persistent_id
          return [:definition_persistent_id, persistent_id.to_s] if persistent_id && persistent_id.to_i != 0
        end
        if definition.respond_to?(:guid)
          guid = definition.guid.to_s
          return [:definition_guid, guid] unless guid.empty?
        end
        return [:definition_object, definition.object_id]
      end

      [:instance, entity_identifier(entity)]
    end

    def component_definition_name(definition, entity)
      name = definition.name.to_s.strip if definition&.respond_to?(:name)
      return name unless name.nil? || name.empty?

      name = entity.name.to_s.strip if entity.respond_to?(:name)
      return name unless name.empty?

      "Component Definition ##{entity_identifier(entity)}"
    end

    def component_issue_path(entity, definition, owner_path)
      name = entity.name.to_s.strip if entity.respond_to?(:name)
      name = component_definition_name(definition, entity) if name.nil? || name.empty?
      (owner_path + [name]).join(' / ')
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

    def entity_tag_name(entity)
      layer = entity.layer if entity.respond_to?(:layer)
      name = layer.name.to_s.strip if layer&.respond_to?(:name)
      return '' if name.nil? || name.empty? || %w[Untagged Layer0].include?(name)

      name
    rescue StandardError
      ''
    end

    def back_material?(entity)
      entity.respond_to?(:back_material) && !entity.back_material.nil?
    end

    def unnecessary_back_material?(face, inherited_material)
      effective_material = face.material || inherited_material
      back_material?(face) && !@material_transparency.transparent?(effective_material)
    end

    def material_check_definitions
      mode = rm_inspection? ? :rm : :modeling
      COMMON_MATERIAL_CHECK_DEFINITIONS.merge(MATERIAL_MODE_CHECK_DEFINITIONS.fetch(mode))
    end

    def rm_inspection?
      @inspection_type == 'rm'
    end

    def empty_rm_modeling_pairs
      RmModelingTagCatalog::RM_KIND_ORDER.to_h { |kind| [kind, []] }
    end

    def scoped_overlap_contexts(contexts)
      return Array(contexts).select { |context| context[:visible] } if @overlap_scope == 'visible'

      Array(contexts)
    end

    def solid?(entity)
      definition = entity.definition if entity.respond_to?(:definition)
      return definition.manifold? if definition&.respond_to?(:manifold?)

      entity.respond_to?(:manifold?) && entity.manifold?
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
