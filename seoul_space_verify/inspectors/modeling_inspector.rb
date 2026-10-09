# frozen_string_literal: true
# encoding: UTF-8

require_relative '../services/material_transparency_cache'
require_relative '../services/world_face_geometry'
require_relative '../bridges/orientation_native_bridge'
require_relative '../bridges/edge_native_bridge'
require_relative 'solid_overlap_inspector'
require_relative '../domain/rm_modeling_tag_catalog'
require_relative 'rm_door_adjacency_inspector'

tag_catalog_api = %i[catalog_error? parse_tag valid_tag?]
unless tag_catalog_api.all? { |method_name| SeoulSpaceVerify::RmModelingTagCatalog.method_defined?(method_name) }
  previous_verbose = $VERBOSE
  begin
    $VERBOSE = nil
    load File.join(__dir__, '..', 'domain', 'rm_modeling_tag_catalog.rb')
  ensure
    $VERBOSE = previous_verbose
  end
end

module SeoulSpaceVerify
  class ModelingInspector
    MAX_DETAILS_PER_RULE = 200
    DEFAULT_OVERLAP_THIN_THRESHOLD_INCHES = 0.05
    DEFAULT_DIRECT_OVERLAP_THRESHOLD_INCHES = 0.1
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
        door_adjacency_entries,
        enabled_rule_ids,
        native_overlap_types = {},
        native_pair_counts = {},
        native_edge = false,
        native_edge_count = 0,
        native_orientation = false,
        native_orientation_count = 0,
        on_finish = nil
      )
        @inspector = inspector
        @root = root
        @on_finish = on_finish
        @finished = false
        @current_step = 0
        @completed_work = 0
        @solid_count = contexts.count do |context|
          inspector.send(:inspection_solid_context?, context) && context[:definition_primary]
        end
        @overlap_pair_count = native_pair_counts.fetch(:solid_overlap, 0)
        @rm_modeling_overlap_pair_count = native_pair_counts.fetch(:rm_modeling_overlap, 0)
        @steps = []
        @steps << {
          rule_id: :solid_leaf,
          rule_current: 1,
          rule_total: 1,
          label: "Solid여부 확인 · Solid-Group #{inspector.send(:prepared_unique_group_count)}개, " \
                 "조상 Group #{inspector.send(:prepared_unique_ancestor_group_count)}개 고유화",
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
        if enabled_rule_ids.include?(:edge)
          raise 'Native Edge 검사를 준비하지 못했습니다.' unless native_edge

          @steps << native_edge_step(native_edge_count)
        end
        @steps << {
          rule_id: :tag,
          rule_current: 1,
          rule_total: 1,
          label: '태그 확인',
          publish: true,
          action: -> { inspector.send(:inspect_tag_contexts, tag_contexts) }
        } if enabled_rule_ids.include?(:tag)
        if enabled_rule_ids.include?(:reversed_face)
          raise 'Native Face 방향 검사를 준비하지 못했습니다.' unless native_orientation

          @steps << native_orientation_step(native_orientation_count)
        end
        if enabled_rule_ids.include?(:solid_overlap)
          raise 'Native Solid Overlap 검사를 준비하지 못했습니다.' unless native_overlap_types[:solid_overlap]

          @steps << native_overlap_step(
            :solid_overlap,
            native_overlap_types[:solid_overlap],
            native_pair_counts.fetch(:solid_overlap, 0)
          )
        end
        @steps.concat(door_adjacency_steps(door_adjacency_entries)) if enabled_rule_ids.include?(:door_contact)
        if enabled_rule_ids.include?(:rm_modeling_overlap)
          raise 'Native Modeling-RM Overlap 검사를 준비하지 못했습니다.' unless native_overlap_types[:rm_modeling_overlap]

          @steps << native_overlap_step(
            :rm_modeling_overlap,
            native_overlap_types[:rm_modeling_overlap],
            native_pair_counts.fetch(:rm_modeling_overlap, 0)
          )
        end
        @total_steps = @steps.sum { |step| step.fetch(:weight, 1) }
      end

      def advance
        return completed_payload if complete?

        step = @steps.fetch(@current_step)
        rule = @inspector.send(:rule_result, step[:rule_id])
        rule[:status] = 'running'
        action_result = step[:action].call
        if action_result.is_a?(Hash) && action_result[:pending]
          step_progress = action_step_progress(action_result, step)
          current = @completed_work + (step.fetch(:weight, 1).to_f * step_progress)
          return {
            ok: true,
            completed: false,
            current: current,
            total: total_steps,
            percent: total_steps.zero? ? 0 : ((current.to_f / total_steps) * 100).round,
            label: action_result[:label] || step[:label],
            rule_id: step[:rule_id].to_s,
            rule_current: action_result[:current].to_i,
            rule_total: action_result[:total].to_i,
            rule_progress: step_progress,
            stage: action_result[:stage],
            stage_count: action_result[:stage_count],
            stage_current: action_result[:stage_current],
            stage_total: action_result[:stage_total],
            issue_count: @inspector.send(:current_issue_count),
            rule: nil
          }
        end
        @current_step += 1
        @completed_work += step.fetch(:weight, 1)
        rule[:status] = 'completed' if step[:rule_current] >= step[:rule_total]
        action_result = {} unless action_result.is_a?(Hash)

        payload = {
          ok: true,
          completed: complete?,
          current: @completed_work,
          total: total_steps,
          percent: total_steps.zero? ? 100 : ((@completed_work.to_f / total_steps) * 100).round,
          label: action_result[:label] || step[:label],
          rule_id: step[:rule_id].to_s,
          rule_current: action_result[:current] || step[:rule_current],
          rule_total: action_result[:total] || step[:rule_total],
          rule_progress: action_result.key?(:progress_ratio) ? clamp_progress(action_result[:progress_ratio]) : 1.0,
          stage: action_result[:stage],
          stage_count: action_result[:stage_count],
          stage_current: action_result[:stage_current],
          stage_total: action_result[:stage_total],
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

      def action_step_progress(action_result, step)
        return clamp_progress(action_result[:progress_ratio]) if action_result.key?(:progress_ratio)

        weight = step.fetch(:weight, 1).to_f
        return 0.0 unless weight.positive?

        clamp_progress(action_result[:current].to_f / weight)
      end

      def clamp_progress(value)
        [[value.to_f, 0.0].max, 1.0].min
      end

      def complete?
        @current_step >= @steps.length
      end

      def cancel
        return cancelled_payload if @cancelled

        @cancelled = true
        @inspector.send(:cancel_incomplete_rules)
        @inspector.send(:cancel_overlap_session)
        @inspector.send(:cancel_orientation_session)
        @inspector.send(:cancel_edge_session)
        @inspector.send(:cancel_adjacency_session)
        finish
        cancelled_payload
      end

      private

      def native_orientation_step(solid_count)
        count = [solid_count.to_i, 1].max
        {
          rule_id: :reversed_face,
          rule_current: count,
          rule_total: count,
          weight: count,
          label: "Face 방향 검사 0 / #{solid_count} Solid",
          publish: true,
          action: -> { @inspector.send(:advance_native_orientation, solid_count) }
        }
      end

      def native_edge_step(geometry_count)
        count = [geometry_count.to_i, 1].max
        {
          rule_id: :edge,
          rule_current: count,
          rule_total: count,
          weight: count,
          label: "Edge 검사 0 / #{geometry_count} Geometry",
          publish: true,
          action: -> { @inspector.send(:advance_native_edge, geometry_count) }
        }
      end

      def native_overlap_step(rule_id, type, pair_count)
        count = [pair_count.to_i, 1].max
        label = rule_id == :rm_modeling_overlap ? 'Modeling과 겹침 검사' : 'Solid 겹침 검사'
        {
          rule_id: rule_id,
          rule_current: count,
          rule_total: count,
          weight: count,
          label: "#{label} 0 / #{pair_count} Pair",
          publish: true,
          action: -> { @inspector.send(:advance_native_overlap, rule_id, type, pair_count) }
        }
      end

      def door_adjacency_steps(entries)
        if entries.is_a?(Hash) && entries[:lazy]
          return [door_adjacency_stage(entries.fetch(:total, 0))]
        end
        if @inspector.send(:native_adjacency_plan?, entries)
          return [native_adjacency_step(entries.fetch(:total, 0))]
        end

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

      def door_adjacency_stage(door_count)
        count = [door_count.to_i, 1].max
        {
          rule_id: :door_contact,
          rule_current: count,
          rule_total: count,
          weight: count,
          label: "Door 검사 0 / #{door_count}",
          publish: true,
          action: -> { @inspector.send(:advance_door_adjacency_stage, door_count) }
        }
      end

      def native_adjacency_step(door_count)
        count = [door_count.to_i, 1].max
        {
          rule_id: :door_contact,
          rule_current: count,
          rule_total: count,
          weight: count,
          label: "Door 검사 0 / #{door_count}",
          publish: true,
          action: -> { @inspector.send(:advance_native_adjacency, door_count) }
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

      def cancelled_payload
        {
          ok: true,
          completed: true,
          cancelled: true,
          current: @completed_work,
          total: total_steps,
          percent: total_steps.zero? ? 0 : ((@completed_work.to_f / total_steps) * 100).round,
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
      reversed_face: {
        title: 'Face 방향 검사',
        description: 'Reversed Face 확인'
      },
      solid_overlap: {
        title: 'Solid 겹침 검사',
        description: ''
      },
      door_contact: {
        title: 'Door 검사',
        description: 'Door가 접하는 RM 개수 확인'
      },
      rm_modeling_overlap: {
        title: 'Modeling과 겹침 검사',
        description: 'RM과 모델링간의 검사'
      }
    }.freeze

    SOLID_ENTITY_CHECK_DEFINITIONS = {
      non_solid_leaf: {
        title: 'Non-Solid',
        description: '말단 Entity가 Solid가 아닌 경우를 확인합니다.'
      },
      raw_geometry: {
        title: 'Raw-Geometry (Edge, Face)',
        description: '하위 Group이 있는 계층에 직접 포함된 Edge와 Face를 확인합니다.'
      },
      disconnected_solid: {
        title: '분리된 형상',
        description: '하나의 RM Solid 내부에 서로 연결되지 않은 형상이 있는지 확인합니다.'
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
          description: '앞면에 재질이 있고 뒷면에는 재질이 없는 Face를 확인합니다.',
          severity: 'warning'
        }
      }
    }.freeze

    EDGE_CHECK_DEFINITIONS = {
      edge_material: {
        title: 'Edge Material',
        description: 'Edge 단위에 적용된 Material을 확인합니다.',
        severity: 'warning',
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
        description: 'tag_catalog.json 파일을 읽고 해석할 수 있는지 확인합니다. TagHelper에서 xlsx파일을 로드하세요'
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
      solid_overlap_inspector = SolidOverlapInspector.new,
      tag_catalog_provider = nil,
      rm_door_adjacency_inspector = RmDoorAdjacencyInspector.new,
      orientation_native_bridge: OrientationNativeBridge,
      edge_native_bridge: EdgeNativeBridge,
      model_provider: nil
    )
      @solid_overlap_inspector = solid_overlap_inspector
      @tag_catalog_provider = tag_catalog_provider || -> { RmModelingTagCatalog.load }
      @rm_door_adjacency_inspector = rm_door_adjacency_inspector
      @orientation_native_bridge = orientation_native_bridge
      @edge_native_bridge = edge_native_bridge
      @model_provider = model_provider
      @confirmed_overlap_records_by_type = {}
      @native_overlap_types_by_pair = {}
      @prepared_unique_group_count = 0
      @prepared_unique_ancestor_group_count = 0
    end

    def inspect(
      root,
      ancestor_path = [],
      enabled_rule_ids = nil,
      inspection_type = 'modeling',
      overlap_scope = 'all',
      reference_root = nil,
      reference_ancestor_path = [],
      building_type = 'subway',
      overlap_thin_threshold_inches: DEFAULT_OVERLAP_THIN_THRESHOLD_INCHES,
      direct_overlap_threshold_inches: DEFAULT_DIRECT_OVERLAP_THRESHOLD_INCHES,
      adjacency_length_tolerance: RmDoorAdjacencyInspector::ADJACENCY_TOLERANCE,
      adjacency_normal_tolerance: RmDoorAdjacencyInspector::NORMAL_TOLERANCE
    )
      clear_overlap_session
      session = begin_inspection(
        root,
        ancestor_path,
        enabled_rule_ids,
        inspection_type,
        overlap_scope,
        reference_root,
        reference_ancestor_path,
        building_type,
        overlap_thin_threshold_inches: overlap_thin_threshold_inches,
        direct_overlap_threshold_inches: direct_overlap_threshold_inches,
        adjacency_length_tolerance: adjacency_length_tolerance,
        adjacency_normal_tolerance: adjacency_normal_tolerance
      )
      session.advance until session.complete?
      inspection_result(root)
    rescue LoadError, StandardError
      session.cancel if session && !session.complete?
      raise
    end

    # Reports the current preparation candidates without modifying the SketchUp model.
    # The shape of root_specs matches prepare_unique_inspection_group_hierarchies!.
    # Shared definitions can change the number and identity of targets as they
    # become unique; candidate paths/counts must not be treated as exact changes.
    def preflight_inspection_preparation(root_specs)
      candidates = []
      inspection_preparation_group_roots(root_specs).uniq do |root, ancestor_path|
        [root.object_id, Array(ancestor_path).map(&:object_id)]
      end.each do |root, ancestor_path|
        collect_inspection_preparation_candidates(root, Array(ancestor_path) + [root], candidates)
      end

      {
        required: !candidates.empty?,
        requires_unique: candidates.any? { |candidate| candidate[:requires_unique] },
        requires_normalization: candidates.any? { |candidate| candidate[:requires_normalization] },
        candidate_group_count: candidates.length,
        candidate_groups: candidates,
        counts_exact: candidates.none? { |candidate| candidate[:requires_unique] }
      }
    end

    def begin_inspection(
      root,
      ancestor_path = [],
      enabled_rule_ids = nil,
      inspection_type = 'modeling',
      overlap_scope = 'all',
      reference_root = nil,
      reference_ancestor_path = [],
      building_type = 'subway',
      overlap_thin_threshold_inches: DEFAULT_OVERLAP_THIN_THRESHOLD_INCHES,
      direct_overlap_threshold_inches: DEFAULT_DIRECT_OVERLAP_THRESHOLD_INCHES,
      adjacency_length_tolerance: RmDoorAdjacencyInspector::ADJACENCY_TOLERANCE,
      adjacency_normal_tolerance: RmDoorAdjacencyInspector::NORMAL_TOLERANCE
    )
      finish_edge_session if @edge_session_started
      finish_adjacency_session if @adjacency_session_started
      @inspection_type = inspection_type.to_s == 'rm' ? 'rm' : 'modeling'
      @overlap_scope = overlap_scope.to_s == 'visible' ? 'visible' : 'all'
      @overlap_thin_threshold_inches = Float(overlap_thin_threshold_inches)
      @direct_overlap_threshold_inches = Float(direct_overlap_threshold_inches)
      unless @overlap_thin_threshold_inches.finite? && @overlap_thin_threshold_inches.positive?
        raise ArgumentError, 'Overlap thin threshold must be finite and positive.'
      end
      unless @direct_overlap_threshold_inches.finite? &&
             @direct_overlap_threshold_inches > @overlap_thin_threshold_inches
        raise ArgumentError, 'Direct overlap threshold must be finite and greater than the thin threshold.'
      end
      @active_rule_ids = normalize_rule_ids(enabled_rule_ids)
      @rules = build_rules
      @material_transparency = MaterialTransparencyCache.new
      @edge_fix_entity_ids = nil
      @grouped_issue_items = {}
      @overlap_session_started = false
      @overlap_verification_state = nil
      @overlap_summaries = {}
      @active_native_check = nil
      @native_overlap_types = {}
      @native_pair_counts = {}
      @overlap_load_ms = nil
      @overlap_loaded_counts = nil
      @overlap_timing_by_rule = {}
      @native_contexts_by_pool = { modeling: {}, rm: {} }
      @native_overlap_types_by_pair = {}
      overlap_records_by_type[@inspection_type] = {}
      @overlap_target_entities = overlap_workspace_entities(root)
      @overlap_parent_transformation = nil
      @orientation_session_started = false
      @active_orientation_check = false
      @orientation_contexts = []
      @edge_session_started = false
      @active_edge_check = false
      @native_unnecessary_results_available = false
      @edge_contexts = []
      @adjacency_session_started = false
      @active_adjacency_check = false
      @door_adjacency_plan = nil
      @door_stage_contexts = []
      @door_stage_options = nil
      @door_stage_entries = nil
      @door_stage_prepared = false
      @door_stage_index = 0
      @overlap_pool_contexts = nil
      @prepared_unique_group_count = 0
      @prepared_unique_ancestor_group_count = 0
      if @active_rule_ids.include?(:rm_modeling_overlap)
        raise ArgumentError, 'Modeling과 겹침 검사에는 RM 검사가 필요합니다.' unless rm_inspection?
        raise ArgumentError, 'Modeling Group을 지정하세요.' unless reference_root
      end

      preparation_roots = [[root, Array(ancestor_path)]]
      if @active_rule_ids.include?(:rm_modeling_overlap)
        preparation_roots << [reference_root, Array(reference_ancestor_path)]
      end
      preparation_counts = prepare_unique_inspection_group_hierarchies!(preparation_roots, root)
      @prepared_unique_group_count = preparation_counts.fetch(:solid, 0)
      @prepared_unique_ancestor_group_count = preparation_counts.fetch(:ancestor, 0)

      contexts = []
      collect_group_contexts(
        root,
        [entity_name(root)],
        Array(ancestor_path) + [root],
        nil,
        compose_transformation(path_transformation(ancestor_path), entity_transformation(root)),
        contexts,
        Array(ancestor_path).all? { |entity| entity_visible_state?(entity) },
        nil
      )
      index_geometry_contexts(contexts)
      reference_contexts = []
      if @active_rule_ids.include?(:rm_modeling_overlap)
        collect_group_contexts(
          reference_root,
          [entity_name(reference_root)],
          Array(reference_ancestor_path) + [reference_root],
          nil,
          compose_transformation(
            path_transformation(reference_ancestor_path),
            entity_transformation(reference_root)
          ),
          reference_contexts,
          Array(reference_ancestor_path).all? { |entity| entity_visible_state?(entity) },
          nil
        )
        index_geometry_contexts(reference_contexts)
      end
      @orientation_contexts = contexts.select do |context|
        inspection_solid_context?(context) && context[:definition_primary]
      end
      @edge_contexts = contexts.select { |context| inspection_solid_context?(context) }
      native_orientation = false
      native_edge = false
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
      door_adjacency_entries = []
      if @active_rule_ids.include?(:door_contact)
        raise ArgumentError, 'Door 검사에는 RM 검사가 필요합니다.' unless rm_inspection?

        @door_stage_contexts = rm_solid_group_contexts(contexts)
        @door_stage_options = { catalog: catalog, building_type: @building_type }
        if adjacency_normal_tolerance != RmDoorAdjacencyInspector::NORMAL_TOLERANCE
          @door_stage_options[:normal_tolerance] = adjacency_normal_tolerance
        end
        door_adjacency_entries = { lazy: true, total: @door_stage_contexts.length }
      end

      scoped_rm_contexts = []
      scoped_modeling_contexts = []
      if @active_rule_ids.include?(:rm_modeling_overlap)
        scoped_rm_contexts = scoped_overlap_contexts(rm_solid_group_contexts(contexts))
        scoped_modeling_contexts = scoped_overlap_contexts(reference_contexts)
        scoped_rm_contexts.each do |context|
          kind = catalog.rm_kind(context[:effective_tag_name], building_type: @building_type)
          context[:rm_overlap_kind] = kind if kind
        end
        scoped_modeling_contexts.each do |context|
          next unless context[:leaf] && context[:solid]

          obstacle_kind = catalog.modeling_kind(
            context[:effective_tag_name],
            building_type: @building_type
          )
          context[:rm_modeling_obstacle_kind] = obstacle_kind if obstacle_kind
        end
      end

      if (@active_rule_ids & %i[solid_overlap rm_modeling_overlap]).any?
        raise 'Solid Overlap Native Inspector를 사용할 수 없습니다.' unless @solid_overlap_inspector.respond_to?(:load_session)

        modeling_pool_contexts = if rm_inspection?
                                   scoped_modeling_contexts
                                 else
                                   scoped_overlap_contexts(contexts)
                                 end
        rm_pool_contexts = rm_inspection? ? scoped_overlap_contexts(rm_solid_group_contexts(contexts)) : []
        @overlap_pool_contexts = {
          modeling: modeling_pool_contexts,
          rm: rm_pool_contexts
        }
        index_native_pool(:modeling, modeling_pool_contexts)
        index_native_pool(:rm, rm_pool_contexts)
        counts = {
          modeling: modeling_pool_contexts.count { |context| context[:leaf] && context[:solid] },
          rm: rm_pool_contexts.count { |context| context[:leaf] && context[:solid] }
        }
        if @active_rule_ids.include?(:solid_overlap)
          type = rm_inspection? ? 'rm' : 'modeling'
          pool_count = counts.fetch(type.to_sym, 0).to_i
          @native_overlap_types[:solid_overlap] = type
          @native_pair_counts[:solid_overlap] = pool_count * (pool_count - 1) / 2
        end
        if @active_rule_ids.include?(:rm_modeling_overlap)
          @native_overlap_types[:rm_modeling_overlap] = 'modeling_rm'
          @native_pair_counts[:rm_modeling_overlap] = counts.fetch(:modeling, 0).to_i * counts.fetch(:rm, 0).to_i
        end
      end
      if @active_rule_ids.include?(:reversed_face)
        raise 'Orientation Native Bridge를 사용할 수 없습니다.' unless @orientation_native_bridge.respond_to?(:available?)
        raise 'Orientation Native Extension을 불러올 수 없습니다.' unless @orientation_native_bridge.available?

        native_orientation = true
      end
      native_edge_count = 0
      if @active_rule_ids.include?(:edge)
        native_edge_count = @edge_contexts.group_by { |context| context[:geometry_key] }.length
        raise 'Edge Native Bridge를 사용할 수 없습니다.' unless @edge_native_bridge.respond_to?(:available?)
        raise 'Edge Native Extension을 불러올 수 없습니다.' unless @edge_native_bridge.available?

        native_edge = true
      end
      InspectionSession.new(
        self,
        root,
        contexts,
        tag_contexts,
        door_adjacency_entries,
        @active_rule_ids,
        @native_overlap_types,
        @native_pair_counts,
        native_edge,
        native_edge_count,
        native_orientation,
        @orientation_contexts.length,
        -> { finish_inspection_sessions }
      )
    end

    def overlap_record(persistent_id_paths, inspection_type = nil)
      pair_key = overlap_cache_key(persistent_id_paths)
      type = overlap_record_type(inspection_type)
      records = overlap_records_by_type[type] || {}
      records[pair_key]
    end

    def clear_overlap_session
      @solid_overlap_inspector.clear_session if @solid_overlap_inspector.respond_to?(:clear_session)
      @orientation_native_bridge.clear_session if @orientation_native_bridge.respond_to?(:clear_session)
      @edge_native_bridge.clear_session if @edge_native_bridge.respond_to?(:clear_session)
      @rm_door_adjacency_inspector.clear_session if @rm_door_adjacency_inspector.respond_to?(:clear_session)
      @native_overlap_types_by_pair = {}
      @confirmed_overlap_records_by_type = {}
      @overlap_verification_state = nil
      @active_native_check = nil
      @orientation_session_started = false
      @active_orientation_check = false
      @edge_session_started = false
      @active_edge_check = false
      @native_unnecessary_results_available = false
      @adjacency_session_started = false
      @active_adjacency_check = false
      @door_adjacency_plan = nil
      true
    end

    def disable_all_soft_edges(root)
      target_ids = edge_fix_targets('soft_edge')
      raise 'Native Edge 검사 결과가 없습니다.' unless target_ids

      mutate_terminal_solid_edges(root, nil, {}) do |entities, effective_material|
        count = 0
        entities.to_a.each do |entity|
          next unless entity_type(entity) == 'Edge'
          next unless target_ids[entity_identifier(entity).to_s]
          raise 'Soft Edge 설정을 변경할 수 없습니다.' unless entity.respond_to?(:soft=)

          entity.soft = false
          count += 1
        end
        count
      end
    end

    def remove_all_unnecessary_edges(root)
      target_ids = native_unnecessary_edge_targets || edge_fix_targets('unnecessary_edge')
      raise 'Native Edge 검사 결과가 없습니다.' unless target_ids

      mutate_terminal_solid_edges(root, nil, {}) do |entities, effective_material|
        unnecessary_edges = entities.to_a.select do |entity|
          next false unless entity_type(entity) == 'Edge'

          target_ids[entity_identifier(entity).to_s]
        end
        next 0 if unnecessary_edges.empty?

        raise '불필요 Edge를 일괄 제거할 수 없습니다.' unless entities.respond_to?(:erase_entities)

        entities.erase_entities(unnecessary_edges)
        unnecessary_edges.length
      end
    end

    def repair_door_adjacency(root, ancestor_path, building_type, length_tolerance, door_entity_ids = nil)
      contexts = []
      collect_group_contexts(
        root,
        [entity_name(root)],
        Array(ancestor_path) + [root],
        nil,
        compose_transformation(path_transformation(ancestor_path), entity_transformation(root)),
        contexts,
        Array(ancestor_path).all? { |entity| entity_visible_state?(entity) },
        nil
      )
      index_geometry_contexts(contexts)
      catalog = @tag_catalog_provider.call
      normalized_building_type = catalog.normalize_building_type(building_type)
      @rm_door_adjacency_inspector.repair_near_misses(
        rm_solid_group_contexts(contexts),
        catalog: catalog,
        building_type: normalized_building_type,
        length_tolerance: RmDoorAdjacencyInspector::ADJACENCY_TOLERANCE,
        door_entity_ids: door_entity_ids
      )
    end

    def split_disconnected_solids(root, ancestor_path, entity_ids = nil)
      contexts = []
      collect_group_contexts(
        root,
        [entity_name(root)],
        Array(ancestor_path) + [root],
        nil,
        compose_transformation(path_transformation(ancestor_path), entity_transformation(root)),
        contexts,
        Array(ancestor_path).all? { |entity| entity_visible_state?(entity) },
        nil
      )
      index_geometry_contexts(contexts)

      requested_ids = Array(entity_ids).map(&:to_s).reject(&:empty?)
      targets = contexts.select do |context|
        next false unless context[:definition_primary] && rm_group_context?(context)
        next false unless context[:terminal] && context[:solid]
        next false unless requested_ids.empty? || requested_ids.include?(entity_identifier(context[:group]).to_s)

        connected_solid_components(context).length > 1
      end
      raise '분리할 RM Solid를 찾을 수 없습니다.' if targets.empty?

      target_ids = targets.map { |context| entity_identifier(context[:group]).to_s }
      created_solids = target_ids.sum do |target_id|
        context = disconnected_solid_context(root, ancestor_path, target_id)
        split_disconnected_solid_context(context)
      end
      {
        split_groups: target_ids.length,
        created_solids: created_solids
      }
    end

    private

    def connected_solid_components(context)
      faces = current_context_entities(context).select { |entity| entity_type(entity) == 'Face' }
      return [] if faces.empty? || faces.any? { |face| !face.respond_to?(:edges) }

      SketchupSolidOverlapVerifier.connected_face_components(faces)
    end

    def disconnected_solid_context(root, ancestor_path, target_id)
      contexts = []
      collect_group_contexts(
        root,
        [entity_name(root)],
        Array(ancestor_path) + [root],
        nil,
        compose_transformation(path_transformation(ancestor_path), entity_transformation(root)),
        contexts,
        Array(ancestor_path).all? { |entity| entity_visible_state?(entity) },
        nil
      )
      context = contexts.find do |candidate|
        candidate[:terminal] && candidate[:solid] && rm_group_context?(candidate) &&
          entity_identifier(candidate[:group]).to_s == target_id.to_s
      end
      raise "분리할 RM Solid #{target_id}를 다시 찾을 수 없습니다." unless context

      context
    end

    def split_disconnected_solid_context(context)
      group = context[:group]
      raise '분리할 Solid Group을 찾을 수 없습니다.' unless group.respond_to?(:entities)

      group.make_unique if group.respond_to?(:make_unique)
      components = connected_solid_components(context)
      raise '분리된 형상을 찾을 수 없습니다.' unless components.length > 1

      # RM hierarchy: level 2 is a classification container (or a single
      # integrated Solid), while level 3 is always a boundary Solid. Splitting
      # by tag presence can create an invalid level 4 when a level 3 Solid has
      # its own tag, so the hierarchy depth must determine the destination.
      if context[:depth].to_i <= 2
        split_tagged_solid_into_children(group, components)
      else
        split_untagged_solid_into_siblings(context, components)
      end

      components.length
    end

    def split_tagged_solid_into_children(group, components)
      source_entities = group.entities
      source_geometry = source_entities.to_a.select do |entity|
        %w[Face Edge].include?(entity_type(entity))
      end
      shell_groups = components.map do |faces|
        create_shell_group(source_entities, faces)
      end
      erase_split_source_geometry(source_entities, source_geometry)
      renumber_solid_groups(shell_groups)
    end

    def split_untagged_solid_into_siblings(context, components)
      group = context[:group]
      parent_context = context[:parent]
      parent_group = parent_context && parent_context[:group]
      unless entity_type(parent_group) == 'Group' && parent_group.respond_to?(:entities)
        raise '분리된 Solid의 상위 Group을 찾을 수 없습니다.'
      end

      parent_entities = parent_group.entities
      ordered_before = ordered_solid_children(parent_entities)
      retained_faces = largest_solid_component(components)
      moved_components = components.reject { |faces| faces.equal?(retained_faces) }
      transformation = entity_transformation(group)
      shell_groups = moved_components.map do |faces|
        create_shell_group(
          parent_entities,
          faces,
          transformation: transformation,
          property_source: group
        )
      end

      moved_geometry = moved_components.flat_map { |faces| component_entities(faces) }.uniq
      erase_split_source_geometry(group.entities, moved_geometry)
      raise '분리 후 기존 Solid가 올바른 Solid가 아닙니다.' unless solid?(group)

      assign_untagged_layer(group)
      renumber_solid_groups(ordered_before + shell_groups)
    end

    def create_shell_group(parent_entities, faces, transformation: nil, property_source: nil)
      raise '분리된 형상을 생성할 Entities를 찾을 수 없습니다.' unless parent_entities&.respond_to?(:add_group)

      shell = parent_entities.add_group
      raise '분리된 형상을 위한 빈 Group을 만들 수 없습니다.' unless shell

      if transformation && shell.respond_to?(:transformation=)
        shell.transformation = transformation
      end
      assign_untagged_layer(shell)
      copy_split_group_properties(property_source, shell) if property_source
      build_shell_geometry(shell, faces)
      raise '분리된 형상을 새 Solid Group으로 만들 수 없습니다.' unless solid?(shell)

      shell
    end

    def build_shell_geometry(group, faces)
      entities = group.entities if group.respond_to?(:entities)
      unless entities&.respond_to?(:build)
        raise '빈 Group에 Solid 형상을 생성할 수 없습니다.'
      end

      descriptors = shell_face_descriptors(faces)
      created_count = 0
      entities.build do |builder|
        descriptors.each do |descriptor|
          face = if descriptor[:holes].empty?
                   builder.add_face(descriptor[:outer_loop])
                 else
                   builder.add_face(descriptor[:outer_loop], holes: descriptor[:holes])
                 end
          raise 'Shell Face를 생성할 수 없습니다.' unless face

          align_split_face_orientation(face, descriptor[:normal])
          copy_split_face_properties(face, descriptor)
          created_count += 1
        end
      end
      unless created_count == descriptors.length
        raise 'Shell의 모든 Face를 생성하지 못했습니다.'
      end
      copy_split_edge_properties(faces, entities)
    end

    def shell_face_descriptors(faces)
      point_cache = {}
      Array(faces).map do |face|
        outer_loop = face.outer_loop
        loops = Array(face.loops)
        holes = loops.reject do |loop|
          loop.equal?(outer_loop) || (loop.respond_to?(:outer?) && loop.outer?)
        end
        {
          outer_loop: split_loop_points(outer_loop, point_cache),
          holes: holes.map { |loop| split_loop_points(loop, point_cache) },
          normal: face.normal,
          material: face.material,
          back_material: face.back_material,
          layer: (face.layer if face.respond_to?(:layer)),
          hidden: (face.hidden? if face.respond_to?(:hidden?))
        }
      end
    end

    def split_loop_points(loop, point_cache)
      points = Array(loop.vertices).map do |vertex|
        point_cache[vertex.object_id] ||= vertex.position
      end
      raise 'Shell Face Loop의 꼭짓점이 3개보다 적습니다.' if points.length < 3

      points
    end

    def align_split_face_orientation(face, source_normal)
      return unless source_normal && face.respond_to?(:normal) && face.respond_to?(:reverse!)

      target_normal = face.normal
      dot = (source_normal.x.to_f * target_normal.x.to_f) +
            (source_normal.y.to_f * target_normal.y.to_f) +
            (source_normal.z.to_f * target_normal.z.to_f)
      face.reverse! if dot.negative?
    end

    def copy_split_face_properties(face, descriptor)
      face.material = descriptor[:material] if face.respond_to?(:material=)
      face.back_material = descriptor[:back_material] if face.respond_to?(:back_material=)
      face.layer = descriptor[:layer] if descriptor[:layer] && face.respond_to?(:layer=)
      face.hidden = descriptor[:hidden] if !descriptor[:hidden].nil? && face.respond_to?(:hidden=)
    end

    def copy_split_group_properties(source, target)
      target.material = source.material if source.respond_to?(:material) && target.respond_to?(:material=)
      if source.respond_to?(:hidden?) && target.respond_to?(:hidden=)
        target.hidden = source.hidden?
      end
      if source.respond_to?(:casts_shadows?) && target.respond_to?(:casts_shadows=)
        target.casts_shadows = source.casts_shadows?
      end
      if source.respond_to?(:receives_shadows?) && target.respond_to?(:receives_shadows=)
        target.receives_shadows = source.receives_shadows?
      end
    end

    def copy_split_edge_properties(source_faces, target_entities)
      source_edges = Array(source_faces).flat_map do |face|
        face.respond_to?(:edges) ? face.edges.to_a : []
      end.uniq
      properties = source_edges.each_with_object({}) do |edge, index|
        key = split_edge_key(edge)
        index[key] = edge if key
      end
      return if properties.empty?

      target_entities.to_a.each do |edge|
        next unless entity_type(edge) == 'Edge'

        source = properties[split_edge_key(edge)]
        next unless source

        edge.soft = source.soft? if source.respond_to?(:soft?) && edge.respond_to?(:soft=)
        edge.smooth = source.smooth? if source.respond_to?(:smooth?) && edge.respond_to?(:smooth=)
        edge.material = source.material if source.respond_to?(:material) && edge.respond_to?(:material=)
        edge.layer = source.layer if source.respond_to?(:layer) && source.layer && edge.respond_to?(:layer=)
        edge.hidden = source.hidden? if source.respond_to?(:hidden?) && edge.respond_to?(:hidden=)
      end
    end

    def split_edge_key(edge)
      return nil unless edge.respond_to?(:start) && edge.respond_to?(:end)

      points = [edge.start.position, edge.end.position].map do |point|
        [point.x.to_f, point.y.to_f, point.z.to_f]
      end
      points.sort
    rescue StandardError
      nil
    end

    def largest_solid_component(components)
      Array(components).max_by do |faces|
        area = Array(faces).sum do |face|
          face.respond_to?(:area) ? face.area.to_f.abs : 0.0
        rescue StandardError
          0.0
        end
        [area, Array(faces).length]
      end
    end

    def component_entities(faces)
      Array(faces).flat_map do |face|
        [face] + (face.respond_to?(:edges) ? face.edges.to_a : [])
      end
    end

    def erase_split_source_geometry(entities, geometry)
      source = Array(geometry).select do |entity|
        !entity.respond_to?(:valid?) || entity.valid?
      end.uniq
      return if source.empty?
      raise '기존 Shell 형상을 제거할 수 없습니다.' unless entities.respond_to?(:erase_entities)

      entities.erase_entities(source)
    end

    def assign_untagged_layer(group)
      model = group.model if group.respond_to?(:model)
      if !model && defined?(Sketchup) && Sketchup.respond_to?(:active_model)
        model = Sketchup.active_model
      end
      layers = model.layers if model&.respond_to?(:layers)
      untagged = layers[0] if layers&.respond_to?(:[])
      group.layer = untagged if untagged && group.respond_to?(:layer=)
    end

    def ordered_solid_children(entities)
      entities.to_a.select do |entity|
        entity_type(entity) == 'Group' && solid?(entity)
      end.sort_by do |entity|
        name = entity.respond_to?(:name) ? entity.name.to_s.strip : ''
        match = /\ASolid(\d+)\z/i.match(name)
        [match ? 0 : 1, match ? match[1].to_i : 0, entity_identifier(entity).to_s]
      end
    end

    def renumber_solid_groups(groups)
      Array(groups).each_with_index do |group, index|
        raise '분리된 Solid Group 이름을 설정할 수 없습니다.' unless group.respond_to?(:name=)

        group.name = "Solid#{index + 1}"
      end
    end

    def edge_fix_targets(code)
      return nil unless @edge_fix_entity_ids

      Array(@edge_fix_entity_ids[code]).to_h { |entity_id| [entity_id.to_s, true] }
    end

    def native_unnecessary_edge_targets
      return nil unless @native_unnecessary_results_available

      ids = Array(@edge_native_bridge.get_edge_ids('unnecessary_edge'))
      ids.to_h { |entity_id| [entity_id.to_s, true] }
    ensure
      finish_edge_session if @native_unnecessary_results_available
      @native_unnecessary_results_available = false
    end

    def mutate_terminal_solid_edges(container, inherited_material, seen_definitions, &block)
      entities = edge_container_entities(container)
      return 0 unless entities

      if entity_type(container) == 'ComponentInstance'
        definition_key = component_definition_key(component_definition(container), container)
        return 0 if seen_definitions[definition_key]

        seen_definitions[definition_key] = true
      end

      effective_material = material?(container) ? container.material : inherited_material
      child_containers = entities.to_a.select { |entity| tag_container?(entity) }
      terminal = (entity_type(container) == 'ComponentInstance' && solid?(container)) ||
                 child_containers.empty?
      if terminal
        return 0 unless solid?(container)

        return yield(entities, effective_material)
      end

      child_containers.sum do |child|
        mutate_terminal_solid_edges(child, effective_material, seen_definitions, &block)
      end
    end

    def edge_container_entities(container)
      return container.entities if entity_type(container) == 'Group' && container.respond_to?(:entities)

      if entity_type(container) == 'ComponentInstance'
        definition = component_definition(container)
        return definition.entities if definition&.respond_to?(:entities)
      end
      nil
    rescue StandardError
      nil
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

      solid_check_definitions = SOLID_ENTITY_CHECK_DEFINITIONS
      unless rm_inspection?
        solid_check_definitions = solid_check_definitions.reject { |key, _definition| key == :disconnected_solid }
      end
      rules[:solid_leaf][:checks] = solid_check_definitions.map do |key, definition|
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
          severity: definition.fetch(:severity, 'error'),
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
          severity: definition.fetch(:severity, 'error'),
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
          id: 'door_contact_one_rm_one_face_set',
          title: 'RM 1개 · 접촉 영역 1곳',
          description: '',
          severity: 'warning',
          count: 0,
          truncated: false,
          show_details: true,
          entity_ids: [],
          items: []
        },
        {
          id: 'door_contact_one_rm_multiple_face_sets',
          title: 'RM 1개 · 접촉 영역 2곳 이상',
          description: '',
          severity: 'warning',
          count: 0,
          truncated: false,
          show_details: true,
          entity_ids: [],
          items: []
        },
        {
          id: 'door_contact_none',
          title: '접촉 RM 없음',
          description: '',
          severity: 'warning',
          count: 0,
          truncated: false,
          show_details: true,
          entity_ids: [],
          items: []
        },
        {
          id: 'door_contact_excess',
          title: '접촉 RM 3개 이상',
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
      container,
      path,
      instance_path,
      inherited_material,
      transformation,
      contexts,
      ancestors_visible,
      inherited_tag_name,
      parent_context = nil,
      component_definition_ancestors = {}
    )
      visible = ancestors_visible && entity_visible_state?(container)
      effective_material = material?(container) ? container.material : inherited_material
      direct_tag_name = entity_tag_name(container)
      effective_tag_name = direct_tag_name.empty? ? inherited_tag_name.to_s : direct_tag_name
      entities = tag_container_entities(container)
      stop_at_solid_component = entity_type(container) == 'ComponentInstance' && solid?(container)
      child_containers = if stop_at_solid_component
                           []
                         else
                           entities.select { |entity| tag_container?(entity) }
                         end
      leaf = child_containers.empty?
      context = {
        group: container,
        path: path,
        instance_path: instance_path,
        parent: parent_context,
        depth: path.length - 1,
        inherited_material: inherited_material,
        effective_material: effective_material,
        leaf: leaf,
        terminal: leaf,
        solid: leaf && solid?(container),
        visible: visible,
        transformation: transformation,
        direct_tag_name: direct_tag_name,
        effective_tag_name: effective_tag_name
      }
      contexts << context
      child_containers.each do |child|
        child_definition_ancestors = component_definition_ancestors
        if entity_type(child) == 'ComponentInstance'
          definition_key = component_definition_key(component_definition(child), child)
          next if component_definition_ancestors[definition_key]

          child_definition_ancestors = component_definition_ancestors.merge(definition_key => true)
        end
        collect_group_contexts(
          child,
          path + [tag_container_name(child)],
          instance_path + [child],
          effective_material,
          compose_transformation(transformation, entity_transformation(child)),
          contexts,
          visible,
          effective_tag_name,
          context,
          child_definition_ancestors
        )
      end
    end

    def index_geometry_contexts(contexts)
      Array(contexts).group_by { |context| geometry_context_key(context) }.each do |key, occurrences|
        placements = placements_for_contexts(occurrences)
        occurrences.each_with_index do |context, index|
          context[:geometry_key] = key
          context[:definition_primary] = index.zero?
          context[:definition_placements] = placements
          context[:persistent_id_path] = persistent_id_path(context[:instance_path])
        end
      end
    end

    def geometry_context_key(context)
      entity = context[:group]
      if entity_type(entity) == 'ComponentInstance'
        [:component_definition, component_definition_key(component_definition(entity), entity)]
      else
        [:group_entity, entity_identifier(entity).to_s]
      end
    end

    def placements_for_contexts(contexts)
      Array(contexts).map do |context|
        {
          entity_id: entity_identifier(context[:group]),
          path: context[:path].join(' / '),
          focus_pid_path: persistent_id_path(context[:instance_path]),
          focus_mode: 'solid_group'
        }
      end.uniq { |placement| placement[:focus_pid_path] }
    end

    def current_context_entities(context)
      current_group_entities(context.fetch(:group))
    end

    def current_group_entities(group)
      definition = group.definition if group.respond_to?(:definition)
      source = definition&.respond_to?(:entities) ? definition.entities : group.entities
      source.to_a
    end

    def inspection_preparation_group_roots(root_specs)
      Array(root_specs).select do |root, ancestor_path|
        entity_type(root) == 'Group' &&
          Array(ancestor_path).none? { |entity| entity_type(entity) == 'ComponentInstance' }
      end
    end

    def collect_inspection_preparation_candidates(group, instance_path, candidates, definition_ancestors = {})
      state = group_hierarchy_state(group, definition_ancestors)
      return unless state[:contains_solid]

      definition = component_definition(group)
      definition_key = component_definition_key(definition, group)
      return if definition_ancestors[definition_key]

      containers = current_group_entities(group).select { |entity| tag_container?(entity) }
      solid_target = containers.empty? && solid?(group)
      requires_unique = shared_group_definition?(group)
      requires_normalization = solid_target && solid_scale_normalization_required?(group)
      if requires_unique || requires_normalization
        candidates << {
          entity_id: entity_identifier(group),
          path: instance_path.map { |entity| entity_name(entity) }.join(' / '),
          persistent_id_path: persistent_id_path(instance_path),
          solid: solid_target,
          requires_unique: requires_unique,
          requires_normalization: requires_normalization
        }
      end

      next_ancestors = definition_ancestors.merge(definition_key => true)
      current_group_entities(group).each do |child|
        next unless entity_type(child) == 'Group'

        collect_inspection_preparation_candidates(
          child, instance_path + [child], candidates, next_ancestors
        )
      end
    end

    def prepare_unique_inspection_group_hierarchies!(root_specs, model_root)
      roots = inspection_preparation_group_roots(root_specs)
      required = roots.any? do |root, _ancestor_path|
        state = group_hierarchy_state(root)
        state[:requires_unique] || state[:requires_normalization]
      end
      return { solid: 0, ancestor: 0 } unless required

      model = inspection_model(model_root)
      unless model&.respond_to?(:start_operation) && model.respond_to?(:commit_operation) &&
             model.respond_to?(:abort_operation)
        raise 'Solid-Group 고유화 작업을 시작할 SketchUp Model을 찾을 수 없습니다.'
      end

      model.start_operation('Prepare Unique Inspection Solid Groups', true)
      counts = { solid: 0, ancestor: 0 }
      begin
        roots.each do |root, ancestor_path|
          make_unique_group_hierarchy!(root, Array(ancestor_path) + [root], counts)
        end
        model.commit_operation
      rescue StandardError
        model.abort_operation
        raise
      end
      counts
    end

    def group_hierarchy_state(group, definition_ancestors = {})
      return { contains_solid: false, requires_unique: false, requires_normalization: false } unless entity_type(group) == 'Group'

      definition = component_definition(group)
      definition_key = component_definition_key(definition, group)
      return { contains_solid: false, requires_unique: false, requires_normalization: false } if definition_ancestors[definition_key]

      next_ancestors = definition_ancestors.merge(definition_key => true)
      containers = current_group_entities(group).select { |entity| tag_container?(entity) }
      child_states = containers.filter_map do |child|
        next unless entity_type(child) == 'Group'

        group_hierarchy_state(child, next_ancestors)
      end
      solid_target = containers.empty? && solid?(group)
      contains_solid = solid_target || child_states.any? { |state| state[:contains_solid] }
      {
        contains_solid: contains_solid,
        requires_unique: (contains_solid && shared_group_definition?(group)) ||
          child_states.any? { |state| state[:requires_unique] },
        requires_normalization: (solid_target && solid_scale_normalization_required?(group)) ||
          child_states.any? { |state| state[:requires_normalization] }
      }
    end

    def make_unique_group_hierarchy!(group, instance_path, counts, definition_ancestors = {})
      state = group_hierarchy_state(group, definition_ancestors)
      return unless state[:contains_solid]

      definition = component_definition(group)
      definition_key = component_definition_key(definition, group)
      return if definition_ancestors[definition_key]

      containers = current_group_entities(group).select { |entity| tag_container?(entity) }
      solid_target = containers.empty? && solid?(group)
      if shared_group_definition?(group)
        validate_unique_group_target!(group, instance_path)
        group.make_unique
        counts[solid_target ? :solid : :ancestor] += 1
      end
      if solid_target && solid_scale_normalization_required?(group)
        validate_scale_normalization_target!(group, instance_path)
        normalize_solid_group_scale!(group, instance_path)
      end

      refreshed_definition = component_definition(group)
      refreshed_key = component_definition_key(refreshed_definition, group)
      next_ancestors = definition_ancestors.merge(refreshed_key => true)
      current_group_entities(group).each do |child|
        next unless entity_type(child) == 'Group'

        make_unique_group_hierarchy!(child, instance_path + [child], counts, next_ancestors)
      end
    end

    SCALE_NORMALIZATION_TOLERANCE = 1.0e-9
    SCALE_GEOMETRY_TOLERANCE_INCHES = 0.001

    def solid_scale_normalization_required?(group)
      transformation = entity_transformation(group)
      return false unless transformation

      matrix = transformation.to_a
      return true if (Float(matrix[15]) - 1.0).abs > SCALE_NORMALIZATION_TOLERANCE

      axes = transformation_axes(transformation)
      magnitudes = axes.map { |axis| scale_vector_length(axis) }
      return true if magnitudes.any? { |length| !length.finite? || (length - 1.0).abs > SCALE_NORMALIZATION_TOLERANCE }

      x, y, z = axes
      return true if scale_vector_dot(x, y).abs > SCALE_NORMALIZATION_TOLERANCE
      return true if scale_vector_dot(x, z).abs > SCALE_NORMALIZATION_TOLERANCE
      return true if scale_vector_dot(y, z).abs > SCALE_NORMALIZATION_TOLERANCE

      scale_vector_dot(scale_vector_cross(x, y), z) < 0.0
    end

    def normalize_solid_group_scale!(group, instance_path)
      old_transformation = group.transformation
      x, y, z = transformation_axes(old_transformation)
      x_length = scale_vector_length(x)
      y_length = scale_vector_length(y)
      z_length = scale_vector_length(z)
      lengths = [x_length, y_length, z_length]
      unless lengths.all? { |length| length.finite? && length.positive? }
        raise 'Solid Group Scale 정규화 오류: 유효하지 않은 축 길이입니다.'
      end

      x_unit = x.map { |value| value / x_length }
      y_unit = y.map { |value| value / y_length }
      z_unit = z.map { |value| value / z_length }
      determinant = scale_vector_dot(scale_vector_cross(x_unit, y_unit), z_unit)
      unless determinant.finite? && determinant.abs > 1.0e-12
        raise 'Solid Group Scale 정규화 오류: 역변환할 수 없는 Transformation입니다.'
      end

      # Orthonormalize the group axes. Any scaling, shear, and reflection
      # are transferred into the definition geometry instead.
      y_projection = scale_vector_dot(y_unit, x_unit)
      y_orthogonal = 3.times.map { |index| y_unit[index] - y_projection * x_unit[index] }
      y_orthogonal_length = scale_vector_length(y_orthogonal)
      unless y_orthogonal_length.finite? && y_orthogonal_length > 1.0e-12
        raise 'Solid Group Scale 정규화 오류: 서로 평행한 축입니다.'
      end
      y_orthogonal.map! { |value| value / y_orthogonal_length }
      z_orthogonal = scale_vector_cross(x_unit, y_orthogonal)
      new_transformation = normalized_solid_transformation(
        old_transformation, x_unit, y_orthogonal, z_orthogonal
      )
      bake = new_transformation.inverse * old_transformation

      entities = group.definition.entities
      geometry = current_group_entities(group)
      vertices = geometry.flat_map do |entity|
        entity.respond_to?(:vertices) ? entity.vertices : []
      end.uniq
      original_faces = scale_world_face_data(geometry, old_transformation)
      raise 'Solid Group Scale 정규화 오류: 이동할 정점이 없습니다.' if vertices.empty?
      unless entities.respond_to?(:transform_entities) && group.respond_to?(:transformation=)
        raise 'Solid Group Scale 정규화 오류: Geometry 변환을 지원하지 않습니다.'
      end

      original_world_points = vertices.map { |vertex| vertex.position.transform(old_transformation).to_a }
      # Apply the affine bake as one geometry transformation. In particular,
      # SketchUp preserves Face orientation when the bake contains a
      # reflection; moving vertices independently reverses every Face.
      entities.transform_entities(bake, geometry)
      group.transformation = new_transformation

      unless group.manifold?
        raise 'Solid Group Scale 정규화 오류: 정규화 후 Solid 상태가 손상되었습니다.'
      end
      # SketchUp may replace Faces and Vertices during transform_entities.
      # Requery current geometry instead of using pre-bake entity references.
      current_geometry = current_group_entities(group)
      current_vertices = current_geometry.flat_map do |entity|
        entity.respond_to?(:vertices) ? entity.vertices : []
      end.uniq
      current_world_points = current_vertices.map do |vertex|
        vertex.position.transform(new_transformation).to_a
      end
      group_path = persistent_id_path(instance_path)
      group_label = "#{entity_name(group)} (ID: #{entity_identifier(group)}, 경로: #{group_path})"
      vertex_match = scale_spatial_match(original_world_points, current_world_points)
      unless vertex_match
        max_error = scale_max_nearest_error(original_world_points, current_world_points)
        raise "Solid Group Scale 정규화 오류: #{group_label}의 월드 정점 위치가 변경되었습니다. " \
              "정점 #{original_world_points.length}→#{current_world_points.length}개, " \
              "최대 근접점 오차 #{format('%.9f', max_error)} inch"
      end

      current_faces = scale_world_face_data(current_geometry, new_transformation)
      old_centers = original_faces.map { |points, _normal| scale_point_center(points) }
      new_centers = current_faces.map { |points, _normal| scale_point_center(points) }
      face_match = scale_spatial_match(old_centers, new_centers) do |old_index, new_index|
        old_points, old_normal = original_faces[old_index]
        new_points, new_normal = current_faces[new_index]
        scale_spatial_match(old_points, new_points) &&
          scale_vector_dot(old_normal, new_normal).positive?
      end
      unless face_match
        max_error = scale_max_nearest_error(original_world_points, current_world_points)
        raise "Solid Group Scale 정규화 오류: #{group_label}의 Face 형상 또는 방향이 변경되었습니다. " \
              "Face #{original_faces.length}→#{current_faces.length}개, " \
              "최대 근접점 오차 #{format('%.9f', max_error)} inch"
      end
    end

    def scale_world_face_data(geometry, transformation)
      geometry.filter_map do |face|
        next unless entity_type(face) == 'Face' && face.respond_to?(:plane) && face.respond_to?(:normal)

        points = face.vertices.map { |vertex| vertex.position.transform(transformation).to_a }
        [points, WorldFaceGeometry.world_plane(face, transformation)[:normal]]
      end
    end

    # Match geometric positions one-to-one, independent of entity order or IDs.
    # The bucket lookup keeps ordinary cases close to linear in vertex count.
    def scale_spatial_match(original, current)
      return nil unless original.length == current.length

      tolerance = SCALE_GEOMETRY_TOLERANCE_INCHES
      squared_tolerance = tolerance * tolerance
      buckets = Hash.new { |hash, key| hash[key] = [] }
      current.each_with_index do |point, index|
        buckets[point.map { |coordinate| (coordinate / tolerance).floor }] << index
      end

      options = original.each_with_index.map do |point, old_index|
        cell = point.map { |coordinate| (coordinate / tolerance).floor }
        matches = []
        (-1..1).each do |dx|
          (-1..1).each do |dy|
            (-1..1).each do |dz|
              buckets.fetch([cell[0] + dx, cell[1] + dy, cell[2] + dz], []).each do |new_index|
                candidate = current[new_index]
                distance_sq = 3.times.sum { |axis| (point[axis] - candidate[axis])**2 }
                next if distance_sq > squared_tolerance
                next if block_given? && !yield(old_index, new_index)

                matches << [new_index, distance_sq]
              end
            end
          end
        end
        return nil if matches.empty?

        matches.sort_by!(&:last)
      end

      assigned = Array.new(current.length)
      augment = lambda do |old_index, seen|
        options[old_index].each do |new_index, _distance|
          next if seen[new_index]

          seen[new_index] = true
          previous = assigned[new_index]
          if previous.nil? || augment.call(previous, seen)
            assigned[new_index] = old_index
            return true
          end
        end
        false
      end

      original.length.times do |old_index|
        return nil unless augment.call(old_index, {})
      end
      assigned
    end

    def scale_point_center(points)
      points.first.length.times.map do |axis|
        points.sum { |point| point[axis] } / points.length.to_f
      end
    end

    # Failure-only diagnostic: maximum nearest-point distance in both directions.
    # A small spatial tree avoids a quadratic scan on large failed Solid Groups.
    def scale_max_nearest_error(original, current)
      return Float::INFINITY if original.empty? || current.empty?

      first_tree = scale_nearest_tree(original)
      second_tree = scale_nearest_tree(current)
      maximum_squared = [
        original.map { |point| scale_nearest_squared_distance(point, second_tree) }.max,
        current.map { |point| scale_nearest_squared_distance(point, first_tree) }.max
      ].max
      Math.sqrt(maximum_squared)
    end

    def scale_nearest_tree(points, depth = 0)
      return nil if points.empty?

      axis = depth % 3
      sorted = points.sort_by { |point| point[axis] }
      middle = sorted.length / 2
      [
        sorted[middle], axis,
        scale_nearest_tree(sorted[0...middle], depth + 1),
        scale_nearest_tree(sorted[(middle + 1)..-1], depth + 1)
      ]
    end

    def scale_nearest_squared_distance(point, node, best = Float::INFINITY)
      return best unless node

      candidate, axis, left, right = node
      distance_sq = 3.times.sum { |index| (point[index] - candidate[index])**2 }
      best = distance_sq if distance_sq < best
      difference = point[axis] - candidate[axis]
      near, far = difference < 0 ? [left, right] : [right, left]
      best = scale_nearest_squared_distance(point, near, best)
      best = scale_nearest_squared_distance(point, far, best) if difference**2 < best
      best
    end

    def normalized_solid_transformation(original, x, y, z)
      Geom::Transformation.axes(
        original.origin,
        Geom::Vector3d.new(*x),
        Geom::Vector3d.new(*y),
        Geom::Vector3d.new(*z)
      )
    end

    def transformation_axes(transformation)
      matrix = transformation.to_a.map { |value| Float(value) }
      unless matrix.length == 16 && matrix.all?(&:finite?) &&
             matrix[15].abs > 1.0e-12
        raise 'Solid Group Scale 정규화 오류: 유효하지 않은 Transformation입니다.'
      end
      [[matrix[0], matrix[1], matrix[2]],
       [matrix[4], matrix[5], matrix[6]],
       [matrix[8], matrix[9], matrix[10]]]
    end

    def scale_vector_dot(first, second)
      (first[0] * second[0]) + (first[1] * second[1]) + (first[2] * second[2])
    end

    def scale_vector_cross(first, second)
      [
        first[1] * second[2] - first[2] * second[1],
        first[2] * second[0] - first[0] * second[2],
        first[0] * second[1] - first[1] * second[0]
      ]
    end

    def scale_vector_length(vector)
      maximum = vector.map(&:abs).max
      return 0.0 if maximum.zero?

      maximum * Math.sqrt(vector.sum { |value| (value / maximum)**2 })
    end

    def validate_scale_normalization_target!(group, instance_path)
      locked = Array(instance_path).find { |entity| entity.respond_to?(:locked?) && entity.locked? }
      return unless locked

      raise "검사 준비 오류: 잠긴 Group 또는 조상 때문에 #{entity_name(group)}의 Scale을 정규화할 수 없습니다."
    end

    def shared_group_definition?(group)
      definition = group.definition if group.respond_to?(:definition)
      return false unless definition&.respond_to?(:instances)

      definition.instances.length > 1
    rescue StandardError => error
      raise "검사 준비 오류: #{entity_name(group)}의 Definition 공유 상태를 확인하지 못했습니다: #{error.message}"
    end

    def validate_unique_group_target!(group, instance_path)
      unless group.respond_to?(:make_unique)
        raise "검사 준비 오류: Solid-Group #{entity_name(group)}을 고유화할 수 없습니다."
      end

      locked_entity = Array(instance_path).find do |entity|
        entity.respond_to?(:locked?) && entity.locked?
      end
      return unless locked_entity

      path = persistent_id_path(instance_path)
      raise "검사 준비 오류: 잠긴 Group 또는 조상 때문에 #{entity_name(group)} (#{path})을 고유화할 수 없습니다."
    end

    def inspection_model(root)
      return root.model if root.respond_to?(:model) && root.model
      return @model_provider.call if @model_provider.respond_to?(:call)
      return Sketchup.active_model if defined?(Sketchup) && Sketchup.respond_to?(:active_model)

      nil
    end

    def inspect_solid_contexts(contexts)
      contexts.each do |context|
        next unless context[:definition_primary]
        next if rm_inspection? && !rm_group_context?(context)

        if rm_inspection? && context[:terminal] && context[:solid]
          component_count = connected_solid_components(context).length
          if component_count > 1
            add_issue(
              :solid_leaf,
              'disconnected_solid',
              context[:group],
              context[:path],
              "Solid 내부에 서로 분리된 형상 #{component_count}개가 있습니다.",
              focus_path: context[:instance_path],
              display_path: context[:path].join(' / '),
              placements: context[:definition_placements]
            )
          end
        end
        next unless context[:terminal] && !context[:solid]

        inspect_leaf_solidity(context)
      end
    end

    def prepare_native_orientation(contexts)
      raise 'Orientation Native Bridge를 사용할 수 없습니다.' unless @orientation_native_bridge.respond_to?(:available?)
      raise 'Orientation Native Extension을 불러올 수 없습니다.' unless @orientation_native_bridge.available?

      @orientation_native_bridge.clear_session
      loaded_count = @orientation_native_bridge.load_batch(contexts).to_i
      raise 'Native orientation solid count does not match the requested batch.' unless loaded_count == contexts.length

      @orientation_session_started = true
      true
    rescue LoadError, StandardError
      @orientation_native_bridge.clear_session if @orientation_native_bridge.respond_to?(:clear_session)
      @orientation_session_started = false
      raise
    end

    def advance_native_orientation(solid_count)
      prepare_native_orientation(@orientation_contexts) unless @orientation_session_started
      unless @active_orientation_check
        @orientation_native_bridge.start_check
        @active_orientation_check = true
      end
      progress = @orientation_native_bridge.get_progress
      current = progress.fetch(:current, 0).to_i
      total = progress.fetch(:total, solid_count).to_i
      unless progress[:completed]
        return {
          pending: true,
          current: current,
          total: total,
          label: "Face 방향 검사 #{current} / #{total} Solid"
        }
      end

      complete_native_orientation(@orientation_native_bridge.get_results)
      finish_orientation_session
      { pending: false, current: total, total: total, label: "Face 방향 검사 #{total} / #{total} Solid" }
    rescue LoadError, StandardError
      finish_orientation_session
      raise
    ensure
      @active_orientation_check = false unless @orientation_session_started
    end

    def complete_native_orientation(results)
      result_table = results.each_with_object({}) do |(key, face_ids), normalized|
        normalized[key.to_s] = Array(face_ids).map(&:to_i)
      end
      @orientation_contexts.each do |context|
        key = context[:persistent_id_path].to_s
        face_ids = result_table[key]
        raise "Native orientation result is missing for #{key}." if face_ids.nil?

        faces_by_id = orientation_faces(context).to_h { |face| [entity_identifier(face).to_i, face] }
        reversed_faces = face_ids.uniq.map { |face_id| faces_by_id[face_id] }
        raise "Native orientation result contains an unknown Face for #{key}." if reversed_faces.any?(&:nil?)

        reversed_faces.each { |face| add_reversed_face_issue(context, face) }
      end
    end

    def orientation_faces(context)
      current_context_entities(context).select do |entity|
        entity_type(entity) == 'Face' && (!entity.respond_to?(:valid?) || entity.valid?)
      end
    end

    def prepare_native_overlap_session
      pools = @overlap_pool_contexts
      raise 'Solid Overlap 검사 단계가 준비되지 않았습니다.' unless pools

      load_started_at = overlap_clock
      counts = @solid_overlap_inspector.load_session(
        modeling_contexts: pools.fetch(:modeling),
        rm_contexts: pools.fetch(:rm)
      )
      @overlap_load_ms = overlap_elapsed_ms(load_started_at)
      @overlap_loaded_counts = counts
      rejected = if @solid_overlap_inspector.respond_to?(:rejected_contexts_by_pool)
                   @solid_overlap_inspector.rejected_contexts_by_pool || {}
                 else
                   {}
                 end
      expected_modeling = pools.fetch(:modeling).count { |context| context[:leaf] && context[:solid] } -
                          Array(rejected[:modeling]).length
      expected_rm = pools.fetch(:rm).count { |context| context[:leaf] && context[:solid] } -
                    Array(rejected[:rm]).length
      unless counts.fetch(:modeling, 0).to_i == expected_modeling &&
             counts.fetch(:rm, 0).to_i == expected_rm
        raise 'Native overlap solid count does not match the requested batch.'
      end
      report_native_overlap_load_failures(rejected)

      @overlap_session_started = true
    rescue LoadError, StandardError
      @solid_overlap_inspector.clear_session if @solid_overlap_inspector.respond_to?(:clear_session)
      @overlap_session_started = false
      raise
    end

    def report_native_overlap_load_failures(rejected)
      failed = %i[modeling rm].flat_map do |pool|
        Array(rejected[pool]).map { |context| [pool, context] }
      end
      return if failed.empty?

      rule_id = :native_overlap_load_failed
      @rules[rule_id] = {
        id: rule_id.to_s,
        title: 'Native 인식 실패',
        description: 'Native가 인식하지 못해 Overlap 검사에서 제외된 Solid입니다.',
        status: 'completed',
        count: 0,
        truncated: false,
        show_details: true,
        entity_ids: [],
        items: []
      }
      @active_rule_ids << rule_id
      failed.each do |pool, context|
        @native_contexts_by_pool.fetch(pool, {}).delete(context[:persistent_id_path].to_s)
        add_issue(
          rule_id,
          'native_overlap_load_failed',
          context[:group],
          context[:path],
          "#{pool == :modeling ? 'Modeling' : 'RM'} Solid를 Native Manifold로 변환하지 못해 Overlap 검사에서 제외했습니다.",
          focus_path: context[:instance_path],
          display_path: Array(context[:path]).join(' / ')
        )
      end
    end

    def advance_native_overlap(rule_id, type, pair_count)
      prepare_native_overlap_session unless @overlap_session_started
      if overlap_verification_active?(rule_id, type)
        return advance_overlap_verification
      end

      unless @active_native_check == type
        native_started_at = overlap_clock
        @solid_overlap_inspector.start_check(
          type,
          @overlap_thin_threshold_inches,
          @direct_overlap_threshold_inches
        )
        (@overlap_timing_by_rule[rule_id] ||= {})[:native_started_at] = native_started_at
        @active_native_check = type
      end
      progress = @solid_overlap_inspector.progress
      current = progress.fetch(:current, 0).to_i
      total = progress.fetch(:total, pair_count).to_i
      label = overlap_rule_label(rule_id)
      unless progress[:completed]
        return overlap_progress_payload(
          pending: true,
          label: label,
          stage: 1,
          current: current,
          total: total
        )
      end

      @active_native_check = nil
      timing = @overlap_timing_by_rule.fetch(rule_id)
      timing[:native_wall_ms] = overlap_elapsed_ms(timing.fetch(:native_started_at))
      result_started_at = overlap_clock
      keys = ordered_overlap_keys(rule_id, Array(progress[:overlap_keys]))
      direct_key_lookup = Array(progress[:direct_overlap_keys]).each_with_object({}) do |key, lookup|
        lookup[key.to_s] = true
      end
      direct_keys = keys.select { |key| direct_key_lookup[key.to_s] }
      verification_keys = keys.reject { |key| direct_key_lookup[key.to_s] }
      summary = native_overlap_summary(progress, total, keys.length)
      @overlap_summaries[rule_id] = summary

      direct_keys.each do |key|
        verification = verify_overlap_key(rule_id, type, key)
        increment_direct_overlap_summary(summary, verification)
      end

      if verification_keys.empty?
        timing[:result_processing_ms] = overlap_elapsed_ms(result_started_at)
        log_overlap_summary(rule_id, type, summary)
        return overlap_progress_payload(
          pending: false,
          label: label,
          stage: 2,
          current: 0,
          total: 0
        )
      end

      begin_overlap_verification
      @overlap_verification_state = {
        rule_id: rule_id,
        type: type,
        keys: verification_keys,
        index: 0,
        label: label,
        summary: summary
      }
      timing[:result_processing_ms] = overlap_elapsed_ms(result_started_at)
      overlap_progress_payload(
        pending: true,
        label: label,
        stage: 2,
        current: 0,
        total: verification_keys.length
      )
    rescue LoadError, StandardError
      end_overlap_verification
      @overlap_verification_state = nil
      @active_native_check = nil
      raise
    end

    def advance_overlap_verification
      state = @overlap_verification_state
      raise 'SketchUp Solid Overlap 2차 검증 상태가 없습니다.' unless state

      verification_started_at = overlap_clock
      key = state[:keys].fetch(state[:index])
      verification = verify_overlap_key(state[:rule_id], state[:type], key)
      increment_overlap_verification_summary(state[:summary], verification)
      state[:index] += 1
      current = state[:index]
      total = state[:keys].length
      completed = current >= total

      if completed
        end_overlap_verification
        @overlap_verification_state = nil
      end
      timing = @overlap_timing_by_rule.fetch(state[:rule_id])
      timing[:sketchup_work_ms] = timing.fetch(:sketchup_work_ms, 0.0) +
                                 overlap_elapsed_ms(verification_started_at)
      log_overlap_summary(state[:rule_id], state[:type], state[:summary]) if completed

      overlap_progress_payload(
        pending: !completed,
        label: state[:label],
        stage: 2,
        current: current,
        total: total
      )
    rescue LoadError, StandardError
      end_overlap_verification
      @overlap_verification_state = nil
      raise
    end

    def verify_overlap_key(rule_id, type, key)
      return verify_rm_modeling_overlap_key(type, key) if rule_id == :rm_modeling_overlap

      pool = type == 'rm' ? :rm : :modeling
      first, second = native_same_pool_contexts(pool, key)
      return :failed unless first && second

      result = verify_native_overlap_candidate(type, key, first, second)
      unless result[:ok]
        add_overlap_failure(first, second, result[:message])
        return :failed
      end
      return :normal unless result[:overlap]

      displayed = add_overlap_issue(first, second)
      cache_confirmed_overlap(key, type, result) if displayed
      :overlap
    end

    def verify_rm_modeling_overlap_key(type, key)
      modeling_context, rm_context = native_cross_contexts(key)
      return :failed unless modeling_context && rm_context

      kind = rm_context[:rm_overlap_kind]
      obstacle_kind = modeling_context[:rm_modeling_obstacle_kind]
      return :failed unless kind && obstacle_kind

      result = verify_native_overlap_candidate(type, key, modeling_context, rm_context)
      unless result[:ok]
        add_rm_modeling_overlap_failure(rm_context, modeling_context, kind, result[:message])
        return :failed
      end
      return :normal unless result[:overlap]

      disposition = rm_modeling_overlap_disposition(kind, obstacle_kind)
      return :overlap if disposition == :normal

      displayed = add_rm_modeling_overlap_issue(
        rm_context,
        modeling_context,
        kind,
        disposition
      )
      cache_confirmed_overlap(key, type, result) if displayed
      :overlap
    end

    def native_overlap_summary(progress, total, candidate_count)
      {
        total_pair_count: total.to_i,
        non_positive_volume_count: progress.fetch(:non_positive_volume_count, 0).to_i,
        thin_count: progress.fetch(:thin_count, 0).to_i,
        thick_count: progress.fetch(:thick_count, candidate_count).to_i,
        direct_overlap_count: progress.fetch(:direct_overlap_count, 0).to_i,
        uncertain_count: progress.fetch(:uncertain_count, 0).to_i,
        native_failed_count: progress.fetch(:failed_count, 0).to_i,
        sketchup_normal_count: 0,
        sketchup_failed_count: 0,
        final_overlap_count: 0
      }
    end

    def increment_direct_overlap_summary(summary, verification)
      if verification == :overlap
        summary[:final_overlap_count] += 1
      else
        summary[:native_failed_count] += 1
      end
    end

    def increment_overlap_verification_summary(summary, verification)
      case verification
      when :normal
        summary[:sketchup_normal_count] += 1
      when :overlap
        summary[:final_overlap_count] += 1
      else
        summary[:sketchup_failed_count] += 1
      end
    end

    def log_overlap_summary(rule_id, type, summary)
      puts '[SeoulSpace Verify] Overlap Inspection Summary'
      puts "Rule: #{overlap_rule_label(rule_id)}"
      puts "Type: #{type}"
      puts "Total Pairs: #{summary[:total_pair_count]}"
      puts "Native Volume <= 0: #{summary[:non_positive_volume_count]}"
      puts "Native Thin: #{summary[:thin_count]}"
      puts "Native Thick: #{summary[:thick_count]}"
      puts "Native Direct Overlap: #{summary[:direct_overlap_count]}"
      puts "Native Uncertain: #{summary[:uncertain_count]}"
      puts "Native Failed: #{summary[:native_failed_count]}"
      puts "SketchUp Normal: #{summary[:sketchup_normal_count]}"
      puts "SketchUp Failed: #{summary[:sketchup_failed_count]}"
      puts "Final Overlap: #{summary[:final_overlap_count]}"
      timing = @overlap_timing_by_rule.fetch(rule_id, {})
      counts = @overlap_loaded_counts || {}
      puts "Native Loaded Solids: Modeling=#{counts.fetch(:modeling, 0)}, RM=#{counts.fetch(:rm, 0)}"
      puts "Native Pool Load ms (shared between rules): #{@overlap_load_ms || 'not measured'}"
      puts "Native Phase Wall ms (includes polling delay): #{timing[:native_wall_ms] || 'not measured'}"
      puts "Native Result Processing ms: #{timing[:result_processing_ms] || 'not measured'}"
      puts "SketchUp Verification Work ms (excludes scheduling delay): #{timing.fetch(:sketchup_work_ms, 0.0)}"
    end

    def overlap_clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def overlap_elapsed_ms(started_at)
      ((overlap_clock - started_at) * 1000.0).round(2)
    end

    def ordered_overlap_keys(rule_id, overlap_keys)
      keys = Array(overlap_keys)
      return keys unless rule_id == :rm_modeling_overlap

      order = RmModelingTagCatalog::RM_KIND_ORDER
      keys.sort_by do |key|
        _modeling, rm = native_cross_contexts(key)
        [order.index(rm&.dig(:rm_overlap_kind)) || order.length, key]
      end
    end

    def overlap_verification_active?(rule_id, type)
      state = @overlap_verification_state
      state && state[:rule_id] == rule_id && state[:type] == type
    end

    def overlap_rule_label(rule_id)
      rule_id == :rm_modeling_overlap ? 'Modeling과 겹침 검사' : 'Solid 겹침 검사'
    end

    def overlap_progress_payload(pending:, label:, stage:, current:, total:)
      stage_count = 2
      stage_label = stage == 1 ? 'Native' : 'SketchUp 2차 검증'

      {
        pending: pending,
        current: current,
        total: total,
        stage: stage,
        stage_count: stage_count,
        stage_current: current,
        stage_total: total,
        progress_ratio: staged_progress_ratio(stage, stage_count, current, total),
        label: "#{label} · #{stage_label} #{current} / #{total} Pair"
      }
    end

    def staged_progress_ratio(stage, stage_count, current, total)
      count = [stage_count.to_i, 1].max
      index = [[stage.to_i, 1].max, count].min
      stage_progress = if total.to_i.positive?
                         [[current.to_f / total.to_f, 0.0].max, 1.0].min
                       elsif index == count
                         1.0
                       else
                         0.0
                       end

      ((index - 1).to_f + stage_progress) / count.to_f
    end

    def begin_overlap_verification
      unless @solid_overlap_inspector.respond_to?(:begin_verification_session) &&
             @solid_overlap_inspector.respond_to?(:verify_candidate) &&
             @solid_overlap_inspector.respond_to?(:end_verification_session)
        raise 'SketchUp Solid Overlap 2차 검증기를 사용할 수 없습니다.'
      end
      contexts = @native_contexts_by_pool.values.flat_map(&:values).uniq
      @solid_overlap_inspector.begin_verification_session(contexts, @overlap_target_entities)
    end

    def end_overlap_verification
      return unless @solid_overlap_inspector.respond_to?(:end_verification_session)

      @solid_overlap_inspector.end_verification_session
    rescue StandardError
      nil
    end

    def verify_native_overlap_candidate(type, key, first, second)
      @solid_overlap_inspector.verify_candidate(
        type,
        key,
        first,
        second,
        @overlap_target_entities,
        @overlap_parent_transformation
      )
    end

    def cache_confirmed_overlap(key, type, result)
      record = {
        volume: result[:volume].to_f,
        native_volume: result[:native_volume].to_f,
        geometry: result[:geometry],
        native_type: type,
        pair_key: key,
        direct_overlap: result[:direct_overlap] == true
      }
      record[:sketchup_volume] = result[:sketchup_volume].to_f if result.key?(:sketchup_volume)
      records = overlap_records_by_type
      records[@inspection_type] ||= {}
      records[@inspection_type][key] = record
      @native_overlap_types_by_pair[key] = type
    end

    def overlap_records_by_type
      @confirmed_overlap_records_by_type ||= {}
    end

    def overlap_record_type(inspection_type)
      type = inspection_type.to_s
      type = @inspection_type.to_s if type.empty?
      type == 'rm' ? 'rm' : 'modeling'
    end

    def native_same_pool_contexts(pool, key)
      first_key, second_key = key.to_s.split(':', 2)
      contexts = @native_contexts_by_pool.fetch(pool)
      [contexts[first_key], contexts[second_key]]
    end

    def native_cross_contexts(key)
      first_key, second_key = key.to_s.split(':', 2)
      modeling = @native_contexts_by_pool.fetch(:modeling)
      rm = @native_contexts_by_pool.fetch(:rm)
      if modeling[first_key] && rm[second_key]
        [modeling[first_key], rm[second_key]]
      else
        [modeling[second_key], rm[first_key]]
      end
    end

    def index_native_pool(pool, contexts)
      @native_contexts_by_pool[pool] = Array(contexts).each_with_object({}) do |context, index|
        next unless context[:leaf] && context[:solid]

        index[context[:persistent_id_path].to_s] = context
      end
    end

    def inspect_door_contact(entry)
      summary = @rm_door_adjacency_inspector.contact_summary(entry)
      if summary[:adjacent_count].to_i < 2 &&
         @rm_door_adjacency_inspector.respond_to?(:repairable_door_entity_ids)
        repairable_ids = @rm_door_adjacency_inspector.repairable_door_entity_ids(
          [entry],
          Array(entry[:repair_targets])
        )
        group = entry.dig(:context, :group)
        summary[:repairable] = repairable_ids.include?(entity_identifier(group).to_s)
      end
      inspect_door_contact_summary(entry, summary)
    end

    def native_adjacency_plan?(value)
      @rm_door_adjacency_inspector.respond_to?(:native_plan?) &&
        @rm_door_adjacency_inspector.native_plan?(value)
    end

    def advance_door_adjacency_stage(door_count)
      prepare_door_adjacency_stage unless @door_stage_prepared
      return advance_native_adjacency(door_count) if native_adjacency_plan?(@door_adjacency_plan)

      entries = Array(@door_stage_entries)
      if entries.empty?
        return { pending: false, current: 0, total: 0, label: 'Door 검사 0 / 0' }
      end

      entry = entries.fetch(@door_stage_index)
      inspect_door_contact(entry)
      @door_stage_index += 1
      completed = @door_stage_index >= entries.length
      {
        pending: !completed,
        current: @door_stage_index,
        total: entries.length,
        label: "Door 검사 #{@door_stage_index} / #{entries.length}"
      }
    end

    def prepare_door_adjacency_stage
      entries = @rm_door_adjacency_inspector.prepare(
        @door_stage_contexts,
        **@door_stage_options
      )
      @door_stage_entries = entries
      @door_stage_prepared = true
      return unless native_adjacency_plan?(entries)

      @adjacency_session_started = true
      @door_adjacency_plan = entries
    rescue LoadError, StandardError
      @rm_door_adjacency_inspector.clear_session if @rm_door_adjacency_inspector.respond_to?(:clear_session)
      @adjacency_session_started = false
      @door_adjacency_plan = nil
      @door_stage_prepared = false
      raise
    end

    def advance_native_adjacency(door_count)
      unless @active_adjacency_check
        @rm_door_adjacency_inspector.start_native_check
        @active_adjacency_check = true
      end
      progress = @rm_door_adjacency_inspector.native_progress
      current = progress.fetch(:current, 0).to_i
      total = progress.fetch(:total, door_count).to_i
      unless progress[:completed]
        return {
          pending: true,
          current: current,
          total: total,
          label: "Door 검사 #{current} / #{total}"
        }
      end

      complete_native_adjacency(@rm_door_adjacency_inspector.native_results)
      finish_adjacency_session
      { pending: false, current: total, total: total, label: "Door 검사 #{total} / #{total}" }
    rescue LoadError, StandardError
      finish_adjacency_session
      raise
    ensure
      @active_adjacency_check = false unless @adjacency_session_started
    end

    def complete_native_adjacency(results)
      result_table = results.each_with_object({}) do |(key, value), normalized|
        normalized[key.to_s] = value
      end
      doors_by_key = @door_adjacency_plan.fetch(:doors_by_key)
      targets_by_key = @door_adjacency_plan.fetch(:targets_by_key, {})
      repairable_lookup = {}
      if @rm_door_adjacency_inspector.respond_to?(:repairable_door_entity_ids)
        repairable_doors = doors_by_key.filter_map do |key, entry|
          value = result_table[key.to_s]
          next unless value

          contact_count = (value[:adjacent_count] || value['adjacent_count']).to_i
          entry if contact_count < 2
        end
        repairable_lookup = @rm_door_adjacency_inspector.repairable_door_entity_ids(
          repairable_doors,
          targets_by_key.values
        ).each_with_object({}) { |entity_id, lookup| lookup[entity_id.to_s] = true }
      end

      doors_by_key.each do |key, entry|
        raise "Native adjacency result is missing for #{key}." unless result_table.key?(key.to_s)

        value = result_table.fetch(key.to_s)
        contact_count = (value[:adjacent_count] || value['adjacent_count']).to_i
        target_keys = Array(value[:adjacent_target_keys] || value['adjacent_target_keys']).map(&:to_s)
        group = entry.dig(:context, :group)
        summary = {
          adjacent_count: contact_count,
          adjacent_target_paths: target_keys,
          door_face_set_count: nil,
          repairable: repairable_lookup[entity_identifier(group).to_s] == true
        }
        if contact_count == 1
          targets = target_keys.filter_map { |target_key| targets_by_key[target_key] }
          raise "Native adjacency target is missing for #{key}." unless targets.length == 1

          face_summary = @rm_door_adjacency_inspector.contact_summary(entry, candidates: targets)
          summary[:door_face_set_count] = face_summary[:door_face_set_count]
        end
        inspect_door_contact_summary(entry, summary)
      end
    end

    def inspect_door_contact_summary(entry, summary)
      contact_count = summary[:adjacent_count].to_i
      return if contact_count == 2

      context = entry[:context]
      group = context[:group]
      face_set_count = summary[:door_face_set_count].to_i
      code, message = if contact_count.zero?
                        ['door_contact_none', "Door(#{entity_name(group)})와 접하는 RM이 없습니다."]
                      elsif contact_count == 1 && face_set_count <= 1
                        [
                          'door_contact_one_rm_one_face_set',
                          "Door(#{entity_name(group)})가 RM 1개와 한 영역에서 접하고 있습니다."
                        ]
                      elsif contact_count == 1
                        [
                          'door_contact_one_rm_multiple_face_sets',
                          "Door(#{entity_name(group)})가 RM 1개와 #{face_set_count}곳에서 접하고 있습니다."
                        ]
                      else
                        ['door_contact_excess', "Door(#{entity_name(group)})가 RM #{contact_count}개와 접하고 있습니다."]
                      end
      focus_paths = if code == 'door_contact_excess'
                      [
                        persistent_id_path(context[:instance_path]),
                        *Array(summary[:adjacent_target_paths]).map(&:to_s)
                      ].reject(&:empty?).uniq
                    end
      add_issue(
        :door_contact,
        code,
        group,
        context[:path],
        message,
        focus_path: context[:instance_path],
        focus_paths: focus_paths,
        display_path: context[:path].join(' / '),
        repairable: contact_count < 2 && summary[:repairable] == true
      )
    end

    def finish_overlap_session
      return unless @overlap_session_started

      @solid_overlap_inspector.release_solid_pools
    ensure
      @overlap_session_started = false
    end

    def finish_inspection_sessions
      finish_overlap_session
    ensure
      begin
        finish_orientation_session
      ensure
        finish_adjacency_session
      end
    end

    def finish_orientation_session
      return unless @orientation_session_started

      @orientation_native_bridge.clear_session
    ensure
      @orientation_session_started = false
      @active_orientation_check = false
    end

    def cancel_overlap_session
      @overlap_session_cancelled = true
      @solid_overlap_inspector.clear_session
      @overlap_session_started = false
      @overlap_verification_state = nil
      @active_native_check = nil
      @native_overlap_types_by_pair = {}
      overlap_records_by_type.delete(overlap_record_type(nil))
    end

    def cancel_orientation_session
      finish_orientation_session
    end

    def finish_edge_session
      return unless @edge_session_started

      @edge_native_bridge.clear_session
    ensure
      @edge_session_started = false
      @active_edge_check = false
      @native_unnecessary_results_available = false
    end

    def cancel_edge_session
      finish_edge_session
    end

    def finish_adjacency_session
      return unless @adjacency_session_started

      @rm_door_adjacency_inspector.clear_session
    ensure
      @adjacency_session_started = false
      @active_adjacency_check = false
      @door_adjacency_plan = nil
      @door_stage_contexts = []
      @door_stage_options = nil
      @door_stage_entries = nil
      @door_stage_prepared = false
      @door_stage_index = 0
    end

    def cancel_adjacency_session
      finish_adjacency_session
    end

    def add_overlap_issue(first, second)
      add_pair_issue(
        :solid_overlap,
        'solid_overlap',
        first,
        second,
        '두 요소가 겹칩니다.'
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

    def add_rm_modeling_overlap_issue(rm_context, modeling_context, kind, severity)
      label = InspectionSession::RM_KIND_LABELS.fetch(kind)
      modeling_label = rm_modeling_obstacle_label(modeling_context[:rm_modeling_obstacle_kind])
      add_pair_issue(
        :rm_modeling_overlap,
        "rm_modeling_overlap_#{severity}",
        rm_context,
        modeling_context,
        "#{label}가 #{modeling_label}와 겹칩니다.",
        severity: severity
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
        type: 'Solid Entity Pair',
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

    def overlap_cache_key(persistent_id_paths)
      Array(persistent_id_paths).map(&:to_s).sort.join(':')
    end

    def inspect_material_contexts(contexts)
      inspected_material_owners = {}
      contexts.each do |context|
        owner_key = [entity_type(context[:group]), entity_identifier(context[:group]).to_s]
        next if inspected_material_owners[owner_key]

        inspected_material_owners[owner_key] = true
        inspect_group_material(
          context[:group],
          context[:path],
          context[:instance_path],
          context[:definition_placements]
        )
      end

      Array(contexts).group_by { |context| context[:geometry_key] }.each_value do |occurrences|
        primary = occurrences.first
        current_context_entities(primary).each do |entity|
          next unless entity_type(entity) == 'Face'

          missing_front_occurrences = if material?(entity)
                                        []
                                      else
                                        occurrences.reject { |context| context[:effective_material] }
                                      end
          unless missing_front_occurrences.empty?
            focus_context = missing_front_occurrences.first
            add_grouped_entity_issue(
              :material,
              'unpainted_front_face',
              primary[:group],
              focus_context[:path],
              focus_context[:instance_path],
              entity,
              '앞면 재질이 누락된 Face',
              placements: placements_for_contexts(missing_front_occurrences)
            )
          end

          inspect_definition_back_face_material(entity, primary, occurrences)
        end
      end
    end

    def prepare_native_edge(contexts)
      raise 'Edge Native Bridge를 사용할 수 없습니다.' unless @edge_native_bridge.respond_to?(:available?)
      raise 'Edge Native Extension을 불러올 수 없습니다.' unless @edge_native_bridge.available?

      @edge_native_bridge.clear_session
      expected_count = contexts.group_by { |context| context[:geometry_key] }.length
      loaded_count = @edge_native_bridge.load_batch(contexts).to_i
      raise 'Native edge geometry count does not match the requested batch.' unless loaded_count == expected_count

      @edge_session_started = true
      true
    rescue LoadError, StandardError
      @edge_native_bridge.clear_session if @edge_native_bridge.respond_to?(:clear_session)
      @edge_session_started = false
      raise
    end

    def advance_native_edge(geometry_count)
      prepare_native_edge(@edge_contexts) unless @edge_session_started
      unless @active_edge_check
        @edge_native_bridge.start_check
        @active_edge_check = true
      end
      progress = @edge_native_bridge.get_progress
      current = progress.fetch(:current, 0).to_i
      total = progress.fetch(:total, geometry_count).to_i
      unless progress[:completed]
        return {
          pending: true,
          current: current,
          total: total,
          label: "Edge 검사 #{current} / #{total} Geometry"
        }
      end

      complete_native_edges(@edge_native_bridge.get_results, @edge_contexts)
      @native_unnecessary_results_available = true
      @active_edge_check = false
      { pending: false, current: total, total: total, label: "Edge 검사 #{total} / #{total} Geometry" }
    rescue LoadError, StandardError
      finish_edge_session
      raise
    ensure
      @active_edge_check = false unless @edge_session_started
    end

    def complete_native_edges(results, contexts)
      result_table = results.each_with_object({}) do |(key, value), normalized|
        normalized[key.to_s] = {
          unnecessary_edge_count: (value[:unnecessary_edge_count] || value['unnecessary_edge_count']).to_i,
          soft_edge: Array(value[:soft_edge] || value['soft_edge']).map(&:to_s)
        }
      end
      geometry_keys = contexts.map { |context| @edge_native_bridge.geometry_key(context) }.uniq
      missing_keys = geometry_keys.reject { |key| result_table.key?(key) }
      raise "Native edge results are missing #{missing_keys.length} geometries." unless missing_keys.empty?

      soft_ids = result_table.values.flat_map { |value| value[:soft_edge] }.uniq
      unnecessary_count = result_table.values.sum { |value| value[:unnecessary_edge_count] }

      findings = {}
      contexts.each do |context|
        current_context_entities(context).each do |edge|
          next unless entity_type(edge) == 'Edge'

          key = entity_identifier(edge).to_s
          finding = findings[key] ||= { edge: edge, contexts: [] }
          finding[:contexts] << context
        end
      end
      unknown_ids = soft_ids - findings.keys
      raise "Native edge results contain #{unknown_ids.length} unknown Edges." unless unknown_ids.empty?

      soft_lookup = soft_ids.to_h { |id| [id, true] }
      @edge_fix_entity_ids = {
        'edge_material' => [],
        'soft_edge' => [],
        'unnecessary_edge' => []
      }
      findings.each do |key, finding|
        edge = finding[:edge]
        occurrences = finding[:contexts]
        primary = occurrences.first
        placements = placements_for_contexts(occurrences)

        if material?(edge)
          add_issue(
            :edge,
            'edge_material',
            edge,
            primary[:path],
            'Edge 단위에 Material이 적용되어 있습니다.',
            focus_path: primary[:instance_path],
            placements: placements
          )
          @edge_fix_entity_ids['edge_material'] << key
        end
        if soft_lookup[key]
          add_issue(
            :edge,
            'soft_edge',
            edge,
            primary[:path],
            '일부 배치에서 재질 또는 Texture Mapping 경계 Edge에 Soft가 적용되어 있습니다.',
            focus_path: primary[:instance_path],
            placements: placements
          )
          @edge_fix_entity_ids['soft_edge'] << key
        end
      end
      add_edge_summary_count('unnecessary_edge', unnecessary_count)
    end

    def add_edge_summary_count(code, count)
      return if count.to_i <= 0

      rule = @rules.fetch(:edge)
      check = Array(rule[:checks]).find { |entry| entry[:id] == code }
      raise "Edge check #{code} is missing." unless check

      rule[:count] += count.to_i
      check[:count] += count.to_i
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
          '태그가 없습니다.'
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
        add_tag_issue(
          'tag_conflict',
          parent,
          "권장 위치 Group에 태그가 없고 하위 Group의 태그가 서로 다릅니다: #{unique_tags.join(', ')}"
        )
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
        next unless context[:definition_primary]
        next if rm_inspection? && !rm_group_context?(context)

        current_context_entities(context).each do |entity|
          inspect_structure(
            entity,
            context[:group],
            context[:path],
            context[:terminal],
            context[:instance_path],
            context[:definition_placements]
          )
        end
      end
    end

    def current_issue_count
      @active_rule_ids.sum { |rule_id| @rules.fetch(rule_id)[:count] }
    end

    def prepared_unique_group_count
      @prepared_unique_group_count.to_i
    end

    def prepared_unique_ancestor_group_count
      @prepared_unique_ancestor_group_count.to_i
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
        prepared_unique_group_count: @prepared_unique_group_count.to_i,
        prepared_unique_ancestor_group_count: @prepared_unique_ancestor_group_count.to_i,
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

    def inspect_leaf_solidity(context)
      group = context[:group]
      path = context[:path]
      owner_path = entity_type(group) == 'ComponentInstance' ? path[0...-1] : path
      add_issue(
        :solid_leaf,
        'non_solid_leaf',
        group,
        owner_path,
        'Solid가 아닙니다.',
        focus_path: context[:instance_path],
        placements: context[:definition_placements]
      )
    end

    def add_reversed_face_issue(context, face)
      add_grouped_entity_issue(
        :reversed_face,
        'reversed_face',
        context[:group],
        context[:path],
        context[:instance_path],
        face,
        '뒤집힌 Face',
        placements: context[:definition_placements]
      )
    end

    def inspect_group_material(group, path, instance_path, placements)
      # ComponentInstance material is placement state and may legitimately
      # differ between instances sharing one Definition. Do not bake it into
      # shared Definition faces through the Group-material cleanup rule.
      return unless entity_type(group) == 'Group'
      return unless material?(group)

      add_issue(
        :material,
        'group_material',
        group,
        path,
        'Group 단위에 Material이 적용되어 있습니다.',
        focus_path: instance_path,
        placements: placements
      )
    end

    def inspect_definition_back_face_material(entity, primary, occurrences)
      if rm_inspection?
        return unless material?(entity) && !back_material?(entity)

        add_grouped_entity_issue(
          :material,
          'missing_back_face_material',
          primary[:group],
          primary[:path],
          primary[:instance_path],
          entity,
          '뒷면 재질이 누락된 Face',
          placements: placements_for_contexts(occurrences)
        )
        missing_check = detail_rule_for(@rules.fetch(:material), 'missing_back_face_material')
        face_id = entity_identifier(entity)
        missing_check[:entity_ids] << face_id unless missing_check[:entity_ids].include?(face_id)
        return
      end

      # Removing a Definition-owned back material changes every placement.
      # It is therefore safe only when the material is unnecessary in all
      # effective-material variants of that Definition geometry.
      return unless occurrences.all? do |context|
        unnecessary_back_material?(entity, context[:effective_material])
      end

      add_issue(
        :material,
        'back_face_material',
        entity,
        primary[:path],
        '모든 배치에서 불투명한 앞면의 뒷면에 불필요한 재질이 적용되어 있습니다.',
        focus_path: primary[:instance_path],
        placements: placements_for_contexts(occurrences)
      )
    end

    def inspect_structure(entity, owner_group, owner_path, leaf, instance_path, placements)
      type = entity_type(entity)
      return if %w[Group ComponentInstance].include?(type)
      return if leaf && %w[Face Edge].include?(type)

      if %w[Face Edge].include?(type)
        add_grouped_entity_issue(
          :solid_leaf,
          'raw_geometry',
          owner_group,
          owner_path,
          instance_path,
          entity,
          'Raw-Geometry (Edge, Face)',
          placements: placements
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
      item_label,
      placements: nil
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
          type: display_type(entity_type(owner_group)),
          entity_id: entity_identifier(owner_group),
          entity_ids: [],
          path: owner_path.join(' / '),
          message: '',
          focus_pid_path: focus_pid_path
        }
        attach_placements(item, placements)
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
      focus_paths: nil,
      display_path: nil,
      tag_badges: nil,
      placements: nil,
      repairable: nil
    )
      rule = @rules.fetch(rule_id)
      rule[:count] += 1

      detail_rule = detail_rule_for(rule, code)
      detail_rule[:count] += 1 unless detail_rule.equal?(rule)
      entity_id = entity_identifier(entity)
      detail_rule[:entity_ids] ||= []
      detail_rule[:entity_ids] << entity_id unless detail_rule[:entity_ids].include?(entity_id)
      if repairable == true
        detail_rule[:repairable_entity_ids] ||= []
        unless detail_rule[:repairable_entity_ids].include?(entity_id)
          detail_rule[:repairable_entity_ids] << entity_id
        end
      end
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
      item[:focus_pid_paths] = Array(focus_paths).compact unless Array(focus_paths).compact.empty?
      item[:tag_badges] = tag_badges if tag_badges && !tag_badges.empty?
      item[:repairable] = repairable unless repairable.nil?
      attach_placements(item, placements)
      detail_rule[:items] << item
    end

    def attach_placements(item, placements)
      values = Array(placements).compact
      return if values.length <= 1

      item[:placements] = values
      item[:instance_count] = values.length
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

    def inspection_solid_context?(context)
      return false unless context[:leaf] && context[:solid]
      return true unless rm_inspection?

      rm_group_context?(context)
    end

    def rm_solid_group_contexts(contexts)
      Array(contexts).select do |context|
        context[:leaf] && context[:solid] && rm_group_context?(context)
      end
    end

    def rm_group_context?(context)
      entity_type(context[:group]) == 'Group'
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

    def overlap_workspace_entities(entity)
      model = entity.model if entity.respond_to?(:model)
      return model.entities if model&.respond_to?(:entities)

      if defined?(Sketchup) && Sketchup.respond_to?(:active_model)
        active_model = Sketchup.active_model
        return active_model.entities if active_model&.respond_to?(:entities)
      end

      parent_entities(entity)
    rescue StandardError
      parent_entities(entity)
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
