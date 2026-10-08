# frozen_string_literal: true
# encoding: UTF-8

require_relative '../domain/model_building_type'
require_relative '../inspectors/modeling_inspector'
require_relative '../services/modeling_material_service'
require_relative '../services/camera_controller'
require_relative '../services/model_focus_service'
require_relative '../services/overlap_overlay'
require_relative '../inspectors/bounding_box_inspector'
require_relative '../inspectors/unused_items_inspector'

module SeoulSpaceVerify
  class Application
    INSPECTION_TYPES = {
      'modeling' => 'Modeling',
      'rm' => 'RM',
      'bounding_box' => 'Bounding Box',
      'unused' => '미사용 항목'
    }.freeze

    def initialize(
      inspector = ModelingInspector.new,
      material_service = ModelingMaterialService.new,
      focus_service = nil,
      overlay_service = OverlapOverlayService.new,
      bounding_box_inspector = BoundingBoxInspector.new,
      unused_items_inspector = UnusedItemsInspector.new,
      camera_controller = CameraController.new
    )
      @inspector = inspector
      @material_service = material_service
      @camera_controller = camera_controller
      @focus_service = focus_service || ModelFocusService.new(camera_controller: @camera_controller)
      @overlay_service = overlay_service
      @bounding_box_inspector = bounding_box_inspector
      @unused_items_inspector = unused_items_inspector
      @inspected_root = nil
      @inspected_modeling_root = nil
      @bounding_box_target = nil
      @modeling_target = nil
      @rm_target = nil
      @inspected_bounding_box_paths = nil
      @inspection_session = nil
      @inspection_type = 'modeling'
      @overlap_scope = 'all'
      @inspection_rule_ids_by_type = {}
      @inspection_overlap_scopes = {}
      @inspection_building_types = {}
    end

    def group_target_options(role, inspection_type = nil)
      @inspection_type = normalize_inspection_type(inspection_type) if inspection_type
      role = role.to_s
      unless %w[bounding_box modeling rm].include?(role)
        return {
          ok: false,
          role: role,
          options: [],
          message: '지정할 Group 역할을 확인할 수 없습니다.'
        }
      end

      model = Sketchup.active_model
      unless model
        return {
          ok: false,
          role: role,
          options: [],
          message: 'SketchUp 모델이 열려 있지 않습니다.'
        }
      end

      invalidate_targets(model)
      selected_target = target_for(role)
      selected_entity = if valid_bounding_box_target?(selected_target, model)
                          selected_target[:entity]
                        end
      options = model.entities.to_a.filter_map do |entity|
        next unless group?(entity)

        name = entity.respond_to?(:name) ? entity.name.to_s.strip : ''
        name = '(이름 없음)' if name.empty?
        {
          id: entity_identifier(entity).to_s,
          name: name,
          selected: entity.equal?(selected_entity)
        }
      end

      {
        ok: true,
        role: role,
        inspection_type: @inspection_type,
        options: options
      }
    rescue StandardError => e
      {
        ok: false,
        role: role.to_s,
        options: [],
        message: "Group 목록을 확인할 수 없습니다: #{e.message}"
      }
    end

    def choose_group_target(role, entity_id, inspection_type = nil)
      @inspection_type = normalize_inspection_type(inspection_type) if inspection_type
      role = role.to_s
      unless %w[bounding_box modeling rm].include?(role)
        return bounding_box_target_error('지정할 Group 역할을 확인할 수 없습니다.')
      end

      model = Sketchup.active_model
      return bounding_box_target_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      target = if model.respond_to?(:find_entity_by_persistent_id)
                 model.find_entity_by_persistent_id(entity_id.to_i)
               else
                 model.entities.to_a.find do |entity|
                   entity_identifier(entity).to_s == entity_id.to_s
                 end
               end
      return bounding_box_target_error('선택한 Group을 찾을 수 없습니다.') unless target
      return bounding_box_target_error('선택한 항목이 Group이 아닙니다.') unless group?(target)
      return bounding_box_target_error('Outliner의 최상위 Group을 선택하세요.') unless top_level_group?(target, model)

      assign_group_target(role, target)
    rescue StandardError => e
      bounding_box_target_error("Group을 지정할 수 없습니다: #{e.message}")
    end

    def clear_group_target(role, inspection_type = nil)
      @inspection_type = normalize_inspection_type(inspection_type) if inspection_type
      role = role.to_s
      unless %w[bounding_box modeling rm].include?(role)
        return bounding_box_target_error('지정할 Group 역할을 확인할 수 없습니다.')
      end

      cancel_modeling_inspection
      overlay_service.clear
      focus_service.restore
      instance_variable_set("@#{role}_target", nil)
      @inspected_root = nil
      @inspected_modeling_root = nil
      @inspected_bounding_box_paths = nil
      @inspected_ancestor_path = nil
      @inspection_rule_ids = nil
      @inspection_rule_ids_by_type.clear
      @inspection_overlap_scopes.clear
      @inspection_building_types.clear

      payload = selection_payload(@inspection_type)
      payload[:ok] = true
      payload[:cleared_role] = role
      payload[:message] = "#{inspection_label(role)} Group 선택을 해제했습니다."
      payload
    rescue StandardError => e
      bounding_box_target_error("Group 선택을 해제할 수 없습니다: #{e.message}")
    end

    def assign_group_target(role, target)
      model = Sketchup.active_model
      return bounding_box_target_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      other = role.to_s == 'bounding_box' ? @modeling_target : @bounding_box_target
      if role.to_s != 'rm' && valid_bounding_box_target?(other, model) && other[:entity] == target
        return bounding_box_target_error('Bounding Box와 Modeling에는 서로 다른 Group을 지정하세요.')
      end

      cancel_modeling_inspection
      overlay_service.clear
      focus_service.restore
      @inspected_root = nil
      @inspected_modeling_root = nil
      @inspected_bounding_box_paths = nil
      @inspection_rule_ids = nil
      @inspection_rule_ids_by_type.clear
      @inspection_overlap_scopes.clear
      @inspection_building_types.clear
      captured = {
        entity: target,
        model: model,
        ancestor_path: []
      }
      instance_variable_set("@#{role}_target", captured)
      payload = selection_payload(@inspection_type)
      payload[:ok] = true
      payload[:captured_role] = role.to_s
      payload[:message] = "#{inspection_label(role)} Group을 지정했습니다."
      if role.to_s == 'bounding_box' && !payload.dig(:targets, :modeling)
        payload[:message] += ' Bounds 일치 검사를 사용하려면 Modeling 그룹도 지정하세요.'
      end
      payload
    end

    def selection_payload(inspection_type = nil)
      type = normalize_inspection_type(inspection_type)
      label = inspection_label(type)
      invalidate_targets(Sketchup.active_model)
      if type == 'unused'
        model = Sketchup.active_model
        return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model

        return {
          ok: true,
          inspection_type: type,
          model_filename: model_filename(model),
          building_type: ModelBuildingType.from_model(model),
          selection: { name: model_filename(model), entity_id: nil },
          targets: target_summaries(model),
          message: nil
        }
      end
      return bounding_box_selection_payload(Sketchup.active_model) if type == 'bounding_box'

      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      target = target_for(type)
      root = target[:entity] if valid_bounding_box_target?(target, model)

      {
        ok: !root.nil?,
        inspection_type: type,
        model_filename: model_filename(model),
        building_type: ModelBuildingType.from_model(model),
        selection: root && entity_summary(root),
        targets: target_summaries(model),
        message: (root || type == 'modeling') ? nil : "#{label} Group을 지정하세요."
      }
    rescue StandardError => e
      selection_error("선택 항목을 확인할 수 없습니다: #{e.message}")
    end

    # Read-only model-preparation check. This does not create or reset an inspection session.
    def preflight_selected_group_inspection(
      rule_ids = nil,
      inspection_type = nil,
      overlap_scope = 'all',
      building_type = nil
    )
      type = normalize_inspection_type(inspection_type)
      selection_state = selection_payload(type)
      unless selection_state[:ok]
        return { ok: false, preflight_error: true, message: selection_state[:message] }
      end

      selected_rule_ids = selected_inspection_rule_ids(rule_ids, type)
      raise ArgumentError, '점검할 항목을 하나 이상 선택하세요.' if selected_rule_ids.empty?

      rm_modeling_overlap = selected_rule_ids.include?('rm_modeling_overlap')
      door_contact = selected_rule_ids.include?('door_contact')
      if rm_modeling_overlap
        raise ArgumentError, 'Modeling과 겹침 검사는 RM 검사에서만 사용할 수 있습니다.' unless type == 'rm'
        unless valid_bounding_box_target?(@modeling_target, Sketchup.active_model)
          raise ArgumentError, 'Modeling과 겹침 검사에는 Modeling Group을 지정하세요.'
        end
      end
      if door_contact && type != 'rm'
        raise ArgumentError, 'Door 검사는 RM 검사에서만 사용할 수 있습니다.'
      end
      if type == 'unused' && selected_rule_ids != ['unused_items']
        raise ArgumentError, '미사용 항목 확인 규칙을 확인할 수 없습니다.'
      end
      if type == 'bounding_box' && selected_rule_ids.include?('bounding_box_model_bounds') &&
         !valid_bounding_box_target?(@modeling_target, Sketchup.active_model)
        raise ArgumentError, 'Bounds 일치 검사에는 Modeling Group을 지정하세요.'
      end

      tag_check = type != 'bounding_box' && selected_rule_ids.include?('tag')
      building_type = normalize_building_type(building_type) if rm_modeling_overlap || door_contact || tag_check
      model = Sketchup.active_model
      roots = []
      if type == 'modeling' || type == 'rm'
        target = target_for(type)
        roots << [target[:entity], Array(target[:ancestor_path])]
        if rm_modeling_overlap
          roots << [@modeling_target[:entity], Array(@modeling_target[:ancestor_path])]
        end
      end
      preparation = if roots.empty?
                      {
                        required: false, requires_unique: false, requires_normalization: false,
                        candidate_group_count: 0, candidate_groups: [], counts_exact: true
                      }
                    else
                      @inspector.preflight_inspection_preparation(roots)
                    end
      unless preparation.is_a?(Hash) && [true, false].include?(preparation[:required]) &&
             preparation[:candidate_groups].is_a?(Array)
        raise '검사 준비 사전 확인 결과가 올바르지 않습니다.'
      end

      {
        ok: true,
        preflight: preparation,
        inspection_type: type,
        overlap_scope: normalize_overlap_scope(overlap_scope),
        building_type: building_type,
        selected_rule_ids: selected_rule_ids,
        root: selection_state[:selection],
        target_signature: {
          model_identity: model.object_id,
          roots: roots.map do |group, ancestor_path|
            {
              entity_identity: group.object_id,
              entity_id: entity_identifier(group),
              ancestor_identities: ancestor_path.map(&:object_id)
            }
          end
        }
      }
    rescue LoadError, StandardError => e
      { ok: false, preflight_error: true, message: "검사 준비 사전 확인 오류: #{e.message}" }
    end

    def start_selected_group_inspection(
      rule_ids = nil,
      inspection_type = nil,
      overlap_scope = 'all',
      building_type = nil,
      reset_session = true,
      expected_preflight: nil
    )
      if expected_preflight
        current_preflight = preflight_selected_group_inspection(
          rule_ids, inspection_type, overlap_scope, building_type
        )
        return current_preflight unless current_preflight[:ok]

        unless preflight_snapshot_matches?(expected_preflight, current_preflight)
          return current_preflight.merge(
            ok: false,
            preflight_changed: true,
            message: '검사 준비 대상 또는 상태가 변경되었습니다. 다시 확인하세요.'
          )
        end
      end

      @inspection_type = normalize_inspection_type(inspection_type)
      @overlap_scope = normalize_overlap_scope(overlap_scope)
      @inspected_root = nil
      @inspected_modeling_root = nil
      @inspected_bounding_box_paths = nil
      selection_state = selection_payload(@inspection_type)
      return selection_state unless selection_state[:ok]

      selected_rule_ids = selected_inspection_rule_ids(rule_ids, @inspection_type)
      return selection_error('점검할 항목을 하나 이상 선택하세요.') if selected_rule_ids.empty?
      clear_inspection_session if reset_session == true || reset_session.to_s == 'true'
      if @inspection_type == 'unused'
        unless selected_rule_ids == ['unused_items']
          return selection_error('미사용 항목 확인 규칙을 확인할 수 없습니다.')
        end

        model = Sketchup.active_model
        @inspection_session = unused_items_inspector.begin_inspection(model, selected_rule_ids)
        @inspected_root = model
        @inspection_rule_ids = selected_rule_ids
        @inspection_rule_ids_by_type[@inspection_type] = selected_rule_ids
        return {
          ok: true,
          root: selection_state[:selection],
          total: @inspection_session.total_steps,
          solid_count: 0,
          overlap_pair_count: 0,
          rm_modeling_overlap_pair_count: 0,
          selected_rule_ids: selected_rule_ids,
          inspection_type: @inspection_type,
          overlap_scope: 'all',
          building_type: nil
        }
      end
      rm_modeling_overlap = selected_rule_ids.include?('rm_modeling_overlap')
      door_contact = selected_rule_ids.include?('door_contact')
      if rm_modeling_overlap
        return selection_error('Modeling과 겹침 검사는 RM 검사에서만 사용할 수 있습니다.') unless @inspection_type == 'rm'
        unless valid_bounding_box_target?(@modeling_target, Sketchup.active_model)
          return selection_error('Modeling과 겹침 검사에는 Modeling Group을 지정하세요.')
        end
      end
      if door_contact && @inspection_type != 'rm'
        return selection_error('Door 검사는 RM 검사에서만 사용할 수 있습니다.')
      end
      adjacency_length_tolerance = RmDoorAdjacencyInspector::ADJACENCY_TOLERANCE
      tag_check = @inspection_type != 'bounding_box' && selected_rule_ids.include?('tag')
      building_type = normalize_building_type(building_type) if rm_modeling_overlap || door_contact || tag_check
      bounding_box_model_bounds = selected_rule_ids.include?('bounding_box_model_bounds')
      if @inspection_type == 'bounding_box' && bounding_box_model_bounds &&
         !valid_bounding_box_target?(@modeling_target, Sketchup.active_model)
        return selection_error('Bounds 일치 검사에는 Modeling Group을 지정하세요.')
      end

      if @inspection_type == 'bounding_box'
        root = @bounding_box_target[:entity]
        modeling_root = @modeling_target && @modeling_target[:entity]
        paths = bounding_box_target_paths
        @inspection_session = bounding_box_inspector.begin_inspection(
          root,
          modeling_root,
          paths,
          selected_rule_ids
        )
        @inspected_modeling_root = modeling_root
        @inspected_bounding_box_paths = paths
      else
        root = target_for(@inspection_type)[:entity]
        reference_root = rm_modeling_overlap ? @modeling_target[:entity] : nil
        reference_path = rm_modeling_overlap ? @modeling_target[:ancestor_path] : []
        inspection_arguments = [
          root,
          target_ancestor_path(@inspection_type),
          selected_rule_ids,
          @inspection_type,
          @overlap_scope,
          reference_root,
          reference_path,
          building_type
        ]
        inspection_options = {}
        inspection_options[:adjacency_length_tolerance] = adjacency_length_tolerance if door_contact
        if (selected_rule_ids & %w[solid_overlap rm_modeling_overlap]).any?
          inspection_options[:overlap_thin_threshold_inches] =
            ModelingInspector::DEFAULT_OVERLAP_THIN_THRESHOLD_INCHES
          inspection_options[:direct_overlap_threshold_inches] =
            ModelingInspector::DEFAULT_DIRECT_OVERLAP_THRESHOLD_INCHES
        end
        @inspection_session = @inspector.begin_inspection(
          *inspection_arguments,
          **inspection_options
        )
      end
      @inspected_root = root
      @inspection_rule_ids = selected_rule_ids
      @inspection_rule_ids_by_type[@inspection_type] = selected_rule_ids
      @inspection_overlap_scopes[@inspection_type] = @overlap_scope
      @inspection_building_types[@inspection_type] = building_type
      {
        ok: true,
        root: selection_state[:selection],
        total: @inspection_session.total_steps,
        solid_count: @inspection_session.solid_count,
        overlap_pair_count: @inspection_session.overlap_pair_count,
        rm_modeling_overlap_pair_count: if @inspection_session.respond_to?(:rm_modeling_overlap_pair_count)
                                          @inspection_session.rm_modeling_overlap_pair_count
                                        else
                                          0
                                        end,
        selected_rule_ids: selected_rule_ids,
        inspection_type: @inspection_type,
        overlap_scope: @overlap_scope,
        building_type: building_type,
        selections: selection_state[:selections]
      }
    rescue LoadError, StandardError => e
      @inspector.clear_overlap_session if @inspector.respond_to?(:clear_overlap_session)
      @inspection_session = nil
      @inspected_root = nil
      @inspected_modeling_root = nil
      @inspected_bounding_box_paths = nil
      {
        ok: false,
        message: "#{inspection_label} 점검을 준비하는 중 오류가 발생했습니다: #{e.message}"
      }
    end

    def advance_modeling_inspection
      session = @inspection_session
      return selection_error("진행 중인 #{inspection_label} 점검이 없습니다.") unless session

      payload = session.advance
      @inspection_session = nil if payload[:completed]
      payload
    rescue StandardError => e
      session.cancel if session&.respond_to?(:cancel)
      @inspection_session = nil
      {
        ok: false,
        completed: true,
        message: "#{inspection_label} 점검 중 오류가 발생했습니다: #{e.message}"
      }
    end

    def cancel_modeling_inspection
      session = @inspection_session
      return selection_error("진행 중인 #{inspection_label} 점검이 없습니다.") unless session

      begin
        payload = session.cancel if session.respond_to?(:cancel)
      ensure
        @inspection_session = nil
      end
      payload = { ok: true, completed: true, cancelled: true } unless payload.is_a?(Hash)
      payload.merge(
        inspection_type: @inspection_type,
        selections: selection_payload(@inspection_type)[:selections]
      )
    end

    def clear_inspection_session
      session = @inspection_session
      session.cancel if session&.respond_to?(:cancel)
      @inspection_session = nil
      @inspector.clear_overlap_session if @inspector.respond_to?(:clear_overlap_session)
      overlay_service.clear
      focus_service.restore
      true
    rescue StandardError
      @inspection_session = nil
      false
    end

    def remove_edge_materials(inspection_type = nil)
      perform_model_operation(
        "Remove #{inspection_label(inspection_type || @inspection_type)} Edge Materials",
        inspection_type,
        'Edge',
        rerun_rule_ids: ['edge']
      ) do |root|
        removed_count = material_service.remove_edge_materials(root)
        {
          removed_count: removed_count,
          message: "Edge #{removed_count}개의 Material을 기본 재질로 변경했습니다."
        }
      end
    end

    def disable_soft_edges(inspection_type = nil)
      type = normalize_inspection_type(inspection_type || @inspection_type)
      return selection_error('Soft Edge 수정은 Modeling 또는 RM 검사에서만 사용할 수 있습니다.') if type == 'bounding_box'

      perform_model_operation(
        'Disable Soft Edges',
        type,
        'Edge',
        rerun_rule_ids: ['edge']
      ) do |root|
        changed_count = @inspector.disable_all_soft_edges(root)
        {
          changed_count: changed_count,
          message: "Soft Edge #{changed_count}개를 false로 변경했습니다."
        }
      end
    end

    def remove_unnecessary_edges(inspection_type = nil)
      type = normalize_inspection_type(inspection_type || @inspection_type)
      return selection_error('불필요 Edge 수정은 Modeling 또는 RM 검사에서만 사용할 수 있습니다.') if type == 'bounding_box'

      perform_model_operation(
        'Remove Unnecessary Edges',
        type,
        'Edge',
        rerun_rule_ids: ['edge']
      ) do |root|
        removed_count = @inspector.remove_all_unnecessary_edges(root)
        {
          removed_count: removed_count,
          message: "불필요 Edge #{removed_count}개를 제거했습니다."
        }
      end
    end

    def attempt_door_adjacency_repair(inspection_type, *arguments)
      # Accept both (type, entity_ids) and legacy (type, tolerance, unit, entity_ids).
      door_entity_ids = arguments.length >= 3 ? arguments[2] : arguments.first
      type = normalize_inspection_type(inspection_type || @inspection_type)
      return selection_error('Door 자동 수정은 RM 검사에서만 사용할 수 있습니다.') unless type == 'rm'
      return selection_error('검사가 완료된 후 Door를 수정하세요.') if @inspection_session

      length_tolerance = RmDoorAdjacencyInspector::ADJACENCY_TOLERANCE
      invalidate_targets(Sketchup.active_model)
      context = activate_inspection_context(type)
      return context unless context[:ok]

      root = @inspected_root
      return selection_error("먼저 #{inspection_label} Group 검사를 실행하세요.") unless valid_entity?(root)

      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      overlay_service.clear
      focus_service.restore
      result = @inspector.repair_door_adjacency(
        root,
        inspected_ancestor_path,
        @inspection_building_types[type],
        length_tolerance,
        door_entity_ids
      )
      inspection = rerun_inspection(root, ['door_contact'])
      {
        ok: true,
        inspection: inspection,
        partial_inspection: true,
        message: door_repair_message(result)
      }.merge(result)
    rescue StandardError => e
      {
        ok: false,
        message: "Door 수정 중 오류가 발생했습니다: #{e.message}"
      }
    end

    def remove_bounding_box_materials(inspection_type = nil)
      perform_model_operation('Remove BoundingBox Materials', inspection_type) do |root|
        removed_count = bounding_box_inspector.remove_materials(root)
        {
          removed_count: removed_count,
          message: "Bounding Box 내부 Face와 Edge의 재질 #{removed_count}개를 제거했습니다."
        }
      end
    end

    def remove_unused_items(kind, entity_ids = [], inspection_type = 'unused')
      return selection_error('점검이 완료된 후 미사용 항목을 제거하세요.') if @inspection_session
      type = normalize_inspection_type(inspection_type)
      return selection_error('미사용 항목 결과에서 제거 작업을 실행하세요.') unless type == 'unused'
      unless Array(@inspection_rule_ids_by_type['unused']).include?('unused_items')
        return selection_error('먼저 미사용 항목 확인을 실행하세요.')
      end

      @inspection_type = 'unused'
      @inspection_rule_ids = @inspection_rule_ids_by_type['unused']

      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      overlay_service.clear
      focus_service.restore
      operation_started = false
      model.start_operation('Remove Unused Model Items', true)
      operation_started = true
      removed_count = unused_items_inspector.remove(model, kind, entity_ids)
      model.commit_operation
      operation_started = false
      inspection = unused_items_inspector.inspect(model)
      {
        ok: true,
        inspection: inspection,
        removed_count: removed_count,
        message: "미사용 항목 #{removed_count}개를 제거했습니다."
      }
    rescue StandardError => e
      model.abort_operation if operation_started && model&.respond_to?(:abort_operation)
      {
        ok: false,
        message: "미사용 항목 제거 중 오류가 발생했습니다: #{e.message}"
      }
    end

    def assign_bounding_box_tag
      perform_model_operation('Assign Bounding Box Tag', 'bounding_box', '태그') do |root|
        model = Sketchup.active_model
        raise 'Bounding Box Group의 Tag를 변경할 수 없습니다.' unless root.respond_to?(:layer=)
        raise 'SketchUp 모델의 태그 목록에 접근할 수 없습니다.' unless model.respond_to?(:layers)
        raise '잠긴 Bounding Box Group은 Tag를 변경할 수 없습니다.' if root.respond_to?(:locked?) && root.locked?

        layers = model.layers
        tag = layers[BoundingBoxInspector::TAG_NAME]
        created = tag.nil?
        tag ||= layers.add(BoundingBoxInspector::TAG_NAME)
        unless tag&.respond_to?(:name) && tag.name == BoundingBoxInspector::TAG_NAME
          raise 'boundingbox 태그를 정확한 이름으로 생성할 수 없습니다.'
        end

        root.layer = tag
        { message: created ? 'boundingbox Tag를 생성하고 Bounding Box Group에 지정했습니다.' :
          '기존 boundingbox Tag를 Bounding Box Group에 지정했습니다.' }
      end
    end

    def move_bounding_box_to_origin
      return selection_error('점검이 완료된 후 Group을 이동하세요.') if @inspection_session

      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model
      invalidate_targets(model)

      targets = %w[modeling rm bounding_box].map { |role| target_for(role) }
      unless targets.all? { |target| valid_bounding_box_target?(target, model) }
        return selection_error('중심 보정에는 Modeling, RM, Bounding Box Group을 모두 지정해야 합니다.')
      end

      bounds_match = bounding_box_inspector.model_bounds_match?(
        @bounding_box_target[:entity],
        @modeling_target[:entity],
        {
          bounding_box: @bounding_box_target[:ancestor_path],
          modeling: @modeling_target[:ancestor_path]
        }
      )
      unless bounds_match
        return selection_error('Bounding Box가 올바르지 않기 때문에 이동할 수 없습니다.')
      end

      center = bounding_box_inspector.world_center_xy(
        @bounding_box_target[:entity],
        @bounding_box_target[:ancestor_path]
      )
      return selection_error('Bounding Box 중심 좌표를 계산할 수 없습니다.') unless center

      delta = [-center[0], -center[1], 0.0]
      if delta[0].abs <= BoundingBoxInspector::LINEAR_TOLERANCE_INCHES &&
         delta[1].abs <= BoundingBoxInspector::LINEAR_TOLERANCE_INCHES
        return selection_error('Bounding Box의 X, Y 중심이 이미 (0, 0)입니다.')
      end

      distinct_targets = targets.uniq { |target| target[:entity] }
      top_level_targets = distinct_targets.reject do |target|
        distinct_targets.any? do |other|
          other != target && target[:ancestor_path].include?(other[:entity])
        end
      end
      world_translation = Geom::Transformation.translation(delta)
      changes = top_level_targets.map do |target|
        group = target[:entity]
        ancestors = target[:ancestor_path]
        raise '잠긴 Group은 이동할 수 없습니다.' if ([group] + ancestors).any? do |entity|
          entity.respond_to?(:locked?) && entity.locked?
        end
        raise 'Group 변환을 수정할 수 없습니다.' unless group.respond_to?(:transformation=)

        parent_transform = ancestors.reduce(Geom::Transformation.new) do |combined, entity|
          combined * entity.transformation
        end
        new_transform = parent_transform.inverse * world_translation *
          parent_transform * group.transformation
        [group, new_transform]
      end

      operation_started = false
      model.start_operation('Move Verification Groups to Origin', true)
      operation_started = true
      changes.each { |group, transformation| group.transformation = transformation }
      inspection = bounding_box_inspector.inspect(
        @bounding_box_target[:entity],
        @modeling_target[:entity],
        bounding_box_target_paths,
        @inspection_type == 'bounding_box' ? @inspection_rule_ids : nil
      )
      model.commit_operation
      operation_started = false
      @inspection_type = 'bounding_box'
      @inspected_root = @bounding_box_target[:entity]
      @inspected_modeling_root = @modeling_target[:entity]
      @inspected_bounding_box_paths = bounding_box_target_paths
      {
        ok: true,
        inspection: inspection,
        message: format('세 Group을 BB 중심 기준 X %.3f mm, Y %.3f mm 이동했습니다.', delta[0] * 25.4, delta[1] * 25.4)
      }
    rescue StandardError => e
      model.abort_operation if operation_started && model&.respond_to?(:abort_operation)
      { ok: false, message: "중심 보정 중 오류가 발생했습니다: #{e.message}" }
    end

    def split_disconnected_solid(entity_id, inspection_type = nil)
      type = normalize_inspection_type(inspection_type || @inspection_type)
      return selection_error('분리된 형상 수정은 RM 검사에서만 사용할 수 있습니다.') unless type == 'rm'

      id = entity_id.to_s
      return selection_error('분리할 Solid 검사 결과가 없습니다.') if id.empty?

      perform_model_operation(
        'Split Disconnected RM Solid',
        type,
        'Solid'
      ) do |root|
        result = @inspector.split_disconnected_solids(root, inspected_ancestor_path, [id])
        result.merge(
          message: "분리된 Solid #{result[:split_groups]}개를 Solid #{result[:created_solids]}개로 분리했습니다."
        )
      end
    end

    def split_all_disconnected_solids(inspection_type = nil)
      type = normalize_inspection_type(inspection_type || @inspection_type)
      return selection_error('분리된 형상 수정은 RM 검사에서만 사용할 수 있습니다.') unless type == 'rm'

      perform_model_operation(
        'Split All Disconnected RM Solids',
        type,
        'Solid'
      ) do |root|
        result = @inspector.split_disconnected_solids(root, inspected_ancestor_path)
        result.merge(
          message: "분리된 Solid #{result[:split_groups]}개를 Solid #{result[:created_solids]}개로 일괄 분리했습니다."
        )
      end
    end

    def reverse_all_reversed_faces(inspection_type = nil, entity_ids = nil)
      ids = Array(entity_ids).map(&:to_s).reject(&:empty?).uniq
      return selection_error('뒤집을 Face 검사 결과가 없습니다.') if ids.empty?

      perform_model_operation(
        'Reverse All Reversed Faces',
        inspection_type,
        '면',
        rerun_rule_ids: ['reversed_face']
      ) do |_root, model|
        reversed_count = reverse_faces_by_persistent_ids(model, ids)
        {
          reversed_count: reversed_count,
          message: "뒤집힌 Face #{reversed_count}개를 일괄 뒤집었습니다."
        }
      end
    end

    def remove_back_face_material(entity_id, inspection_type = nil)
      perform_model_operation(
        'Remove BackFace Material',
        inspection_type,
        'Material',
        rerun_rule_ids: ['material']
      ) do |_root, model|
        face = find_model_entity_by_persistent_id(model, entity_id)
        removed_count = material_service.remove_back_material_entity(face)
        {
          removed_count: removed_count,
          message: "뒷면 재질 #{removed_count}개를 제거했습니다."
        }
      end
    end

    def remove_all_back_face_materials(inspection_type = nil, entity_ids = nil)
      ids = Array(entity_ids).map(&:to_s).reject(&:empty?).uniq
      return selection_error('제거할 뒷면 재질 검사 결과가 없습니다.') if ids.empty?

      perform_model_operation(
        'Remove All BackFace Materials',
        inspection_type,
        'Material',
        rerun_rule_ids: ['material']
      ) do |_root, model|
        removed_count = ids.sum do |entity_id|
          face = find_model_entity_by_persistent_id(model, entity_id)
          material_service.remove_back_material_entity(face)
        end
        {
          removed_count: removed_count,
          message: "불필요한 뒷면 재질 #{removed_count}개를 제거했습니다."
        }
      end
    end

    def copy_missing_back_face_materials_from_front(inspection_type = nil, entity_ids = nil)
      type = normalize_inspection_type(inspection_type || @inspection_type)
      return selection_error('뒷면 재질 누락 수정은 RM 검사에서만 사용할 수 있습니다.') unless type == 'rm'

      ids = Array(entity_ids).map(&:to_s).reject(&:empty?).uniq
      return selection_error('수정할 뒷면 재질 누락 검사 결과가 없습니다.') if ids.empty?

      perform_model_operation(
        'Copy Front Materials to Missing BackFaces',
        type,
        'Material',
        rerun_rule_ids: ['material']
      ) do |_root, model|
        copied_count = ids.sum do |entity_id|
          face = find_model_entity_by_persistent_id(model, entity_id)
          material_service.copy_front_material_to_back_entity(face)
        end
        {
          copied_count: copied_count,
          message: "뒷면 재질 #{copied_count}개를 앞면 재질과 동일하게 적용했습니다."
        }
      end
    end

    def inherit_group_material(entity_id, inspection_type = nil)
      perform_model_operation(
        'Inherit Group Material',
        inspection_type,
        'Material',
        rerun_rule_ids: ['material']
      ) do |root|
        result = material_service.inherit_group_material(root, entity_id)
        result.merge(
          message: inheritance_message(result)
        )
      end
    end

    def inherit_all_group_materials(inspection_type = nil)
      perform_model_operation(
        'Inherit All Group Materials',
        inspection_type,
        'Material',
        rerun_rule_ids: ['material']
      ) do |root|
        result = material_service.inherit_all_group_materials(root)
        result.merge(
          message: inheritance_message(result)
        )
      end
    end

    def cleanup_tag_merges(inspection_type = nil, entity_ids = nil)
      ids = Array(entity_ids).map(&:to_s).reject(&:empty?).uniq
      return selection_error('정리할 태그 병합 가능 검사 결과가 없습니다.') if ids.empty?

      perform_model_operation(
        'Cleanup Mergeable Tags',
        inspection_type,
        '태그',
        rerun_rule_ids: ['tag']
      ) do |root, model|
        result = ids.each_with_object({ merged_groups: 0, cleared_groups: 0 }) do |entity_id, totals|
          cleaned = cleanup_tag_merge(root, model, entity_id)
          totals[:merged_groups] += 1
          totals[:cleared_groups] += cleaned
        end
        result.merge(
          message: "태그 병합 가능 #{result[:merged_groups]}건을 정리하고 " \
            "하위 Group 태그 #{result[:cleared_groups]}개를 해제했습니다."
        )
      end
    end

    def tag_tree(persistent_id_path, mode = 'path')
      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model
      return selection_error('태그 Tree를 확인할 Group 경로가 없습니다.') if persistent_id_path.to_s.empty?

      instance_path = model.instance_path_from_pid_path(persistent_id_path.to_s)
      entities = instance_path.to_a if instance_path&.respond_to?(:to_a)
      target = entities&.last
      unless target && tag_container?(target)
        return selection_error('태그 Tree를 확인할 Group 또는 Component를 찾을 수 없습니다.')
      end

      normalized_mode = %w[children siblings missing missing_children].include?(mode.to_s) ? mode.to_s : 'path'
      tree = build_tag_tree_for_issue(entities, normalized_mode)

      {
        ok: true,
        persistent_id_path: persistent_id_path.to_s,
        mode: normalized_mode,
        tree: tree
      }
    rescue StandardError => e
      selection_error("태그 Tree를 구성하는 중 오류가 발생했습니다: #{e.message}")
    end

    def select_tag_tree_entities(persistent_id_paths)
      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      paths = Array(persistent_id_paths).map(&:to_s).reject(&:empty?).uniq
      return selection_error('선택할 Entity 경로가 없습니다.') if paths.empty?

      entity_paths = paths.map do |path|
        instance_path = model.instance_path_from_pid_path(path)
        entities = instance_path.to_a if instance_path&.respond_to?(:to_a)
        return selection_error('선택할 Entity를 찾을 수 없습니다.') if entities.nil? || entities.empty?

        entities
      end
      parent_paths = entity_paths.map { |path| path[0...-1] }
      unless parent_paths.drop(1).all? { |path| same_entity_path?(parent_paths.first, path) }
        return selection_error('서로 다른 계층의 Entity는 함께 선택할 수 없습니다.')
      end

      model.active_path = parent_paths.first.empty? ? nil : parent_paths.first
      selection = model.selection
      selection.clear
      targets = entity_paths.map(&:last)
      if selection.respond_to?(:add)
        selection.add(targets)
      elsif selection.respond_to?(:concat)
        selection.concat(targets)
      end
      { ok: true, selected_count: targets.length }
    rescue StandardError => e
      selection_error("Entity 선택 중 오류가 발생했습니다: #{e.message}")
    end


    def focus_entities(options, inspection_type = nil)
      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      settings = options.respond_to?(:each_pair) ? options : {}
      overlay_service.clear
      focus_result = focus_service.focus_entities(model, settings)
      return focus_result unless focus_result[:ok]
      return focus_result unless settings['overlap'] || settings[:overlap]

      paths = Array(settings['visible_paths'] || settings[:visible_paths])
      record = if @inspector.respond_to?(:overlap_record)
                 @inspector.overlap_record(paths, inspection_type)
               elsif @inspector.respond_to?(:overlap_geometry)
                 geometry = @inspector.overlap_geometry(paths, inspection_type)
                 { geometry: geometry } if geometry
               end
      geometry = record&.fetch(:geometry, nil)
      unless geometry
        log_overlap_focus_warning('Overlap geometry를 찾을 수 없습니다.', paths, inspection_type)
        return focus_result.merge(overlay: false)
      end

      log_overlap_volume(record, paths, inspection_type) if record.key?(:volume)
      camera_result = { ok: true }
      if (settings['zoom'] || settings[:zoom]).to_s == 'overlap'
        camera_result = focus_service.frame_overlap(
          model,
          geometry,
          view: settings['view'] || settings[:view] || :iso,
          projection: settings['projection'] || settings[:projection] || :parallel
        )
        log_overlap_camera_warning(camera_result, paths, inspection_type, settings) unless camera_result[:ok]
      end
      overlay_result = overlay_service.show(model, geometry)
      result = focus_result.merge(overlay: overlay_result[:ok], camera: camera_result[:ok])
      result[:overlay_warning] = overlay_result[:message] unless overlay_result[:ok]

      result
    end

    def restore_model_focus
      overlay_service.clear
      focus_service.restore
    end

    private

    def activate_inspection_context(requested_type)
      type = requested_type.to_s
      return selection_error('검사 유형을 확인할 수 없습니다.') unless INSPECTION_TYPES.key?(type)
      return selection_error("먼저 #{inspection_label(type)} Group 점검을 실행하세요.") unless @inspection_rule_ids_by_type.key?(type)

      selection_state = selection_payload(type)
      return selection_state unless selection_state[:ok]

      @inspection_type = type
      @inspection_rule_ids = @inspection_rule_ids_by_type[type]
      @overlap_scope = @inspection_overlap_scopes.fetch(type, 'all')
      if type == 'bounding_box'
        @inspected_root = @bounding_box_target[:entity]
        @inspected_modeling_root = @modeling_target && @modeling_target[:entity]
        @inspected_bounding_box_paths = bounding_box_target_paths
      else
        @inspected_root = target_for(type)[:entity]
        @inspected_modeling_root = nil
        @inspected_bounding_box_paths = nil
        @inspected_ancestor_path = target_for(type)[:ancestor_path]
      end
      { ok: true }
    end

    def perform_model_operation(
      operation_name,
      requested_type = nil,
      kind = 'Material',
      rerun_rule_ids: nil
    )
      return selection_error("점검이 완료된 후 #{kind}을 수정하세요.") if @inspection_session

      invalidate_targets(Sketchup.active_model)

      if requested_type
        context = activate_inspection_context(requested_type)
        return context unless context[:ok]
      end

      root = @inspected_root
      return selection_error("먼저 #{inspection_label} Group 점검을 실행하세요.") unless valid_entity?(root)

      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      overlay_service.clear
      focus_service.restore
      operation_started = false
      model.start_operation(operation_name, true)
      operation_started = true
      details = yield(root, model)
      model.commit_operation
      operation_started = false

      inspection = rerun_inspection(root, rerun_rule_ids)

      {
        ok: true,
        inspection: inspection,
        partial_inspection: !rerun_rule_ids.nil?
      }.merge(details)
    rescue StandardError => e
      model.abort_operation if operation_started && model&.respond_to?(:abort_operation)
      {
        ok: false,
        message: "#{kind} 수정 중 오류가 발생했습니다: #{e.message}"
      }
    end

    def inheritance_message(result)
      "Group Material #{result[:cleared_groups]}개를 해제하고 " \
        "앞면 #{result[:painted_faces]}개, " \
        "뒷면 #{result[:painted_back_faces]}개에 상속했습니다."
    end

    def material_service
      @material_service ||= ModelingMaterialService.new
    end

    def bounding_box_inspector
      @bounding_box_inspector ||= BoundingBoxInspector.new
    end

    def unused_items_inspector
      @unused_items_inspector ||= UnusedItemsInspector.new
    end

    def rerun_inspection(root, rule_ids_override = nil)
      return unused_items_inspector.inspect(root) if @inspection_type == 'unused'

      if @inspection_type == 'bounding_box'
        raise 'Modeling Group을 찾을 수 없습니다.' unless valid_entity?(@inspected_modeling_root)

        return bounding_box_inspector.inspect(
          root,
          @inspected_modeling_root,
          @inspected_bounding_box_paths,
          rule_ids_override || @inspection_rule_ids
        )
      end

      selected_rule_ids = rule_ids_override || @inspection_rule_ids
      rm_modeling_overlap = @inspection_type == 'rm' && Array(selected_rule_ids).map(&:to_s).include?('rm_modeling_overlap')
      tag_check = Array(selected_rule_ids).map(&:to_s).include?('tag')
      door_contact = @inspection_type == 'rm' && Array(selected_rule_ids).map(&:to_s).include?('door_contact')
      arguments = [
        root,
        inspected_ancestor_path,
        selected_rule_ids,
        @inspection_type,
        @overlap_scope
      ]
      if rm_modeling_overlap || tag_check || door_contact
        arguments.concat([
          rm_modeling_overlap ? @modeling_target&.dig(:entity) : nil,
          rm_modeling_overlap ? Array(@modeling_target&.dig(:ancestor_path)) : [],
          @inspection_building_types[@inspection_type]
        ])
      end
      options = {}
      if door_contact
        options[:adjacency_length_tolerance] = RmDoorAdjacencyInspector::ADJACENCY_TOLERANCE
      end
      @inspector.inspect(*arguments, **options)
    end

    def door_repair_message(result)
      repaired = result.fetch(:repaired_doors, 0).to_i
      moved = result.fetch(:moved_faces, 0).to_i
      skipped_locked = result.fetch(:skipped_locked, 0).to_i
      failed = result.fetch(:failed_doors, 0).to_i
      message = "Door #{repaired}개에서 Face #{moved}개 자동 수정을 시도했습니다."
      skips = []
      skips << "잠긴 Door #{skipped_locked}개" if skipped_locked.positive?
      skips << "오류 Door #{failed}개" if failed.positive?
      skips.empty? ? message : "#{message} #{skips.join(', ')}는 제외했습니다."
    end

    def reverse_faces_by_persistent_ids(model, entity_ids)
      Array(entity_ids).sum do |entity_id|
        face = find_model_entity_by_persistent_id(model, entity_id)
        next 0 unless face&.respond_to?(:typename) && face.typename.to_s == 'Face'
        raise '뒤집힌 Face를 수정할 수 없습니다.' unless face.respond_to?(:reverse!)

        face.reverse!
        1
      end
    end

    def find_model_entity_by_persistent_id(model, entity_id)
      return nil unless model&.respond_to?(:find_entity_by_persistent_id)

      model.find_entity_by_persistent_id(Integer(entity_id))
    rescue ArgumentError, TypeError
      nil
    end

    def focus_service
      @focus_service ||= ModelFocusService.new(camera_controller: camera_controller)
    end

    def camera_controller
      @camera_controller ||= CameraController.new
    end

    def overlay_service
      @overlay_service ||= OverlapOverlayService.new
    end

    def inspected_ancestor_path
      @inspected_ancestor_path || []
    end

    def log_overlap_volume(record, paths, _inspection_type)
      native_type = record[:native_type].to_s
      label = native_type == 'modeling_rm' ? 'RM-Modeling Overlap' : 'Solid Overlap'
      puts "[SeoulSpace Verify] #{label}"
      puts "Pair: #{paths.map(&:to_s).join(' ↔ ')}"
      if record.key?(:native_volume) || record.key?(:sketchup_volume)
        puts format('Native Volume: %.9g m³', record.fetch(:native_volume, 0.0).to_f)
        puts format('SketchUp Volume: %.9g m³', record.fetch(:sketchup_volume, record.fetch(:volume, 0.0)).to_f)
      else
        puts format('Volume: %.9g m³', record.fetch(:volume).to_f)
      end
    end

    def log_overlap_focus_warning(message, paths, inspection_type)
      puts '[SeoulSpace Verify] Overlap Focus Warning'
      puts "Inspection Type: #{normalize_inspection_type(inspection_type)}"
      puts "Pair: #{paths.map(&:to_s).join(' ↔ ')}"
      puts "Message: #{message}"
    end

    def log_overlap_camera_warning(result, paths, inspection_type, settings)
      view = settings['view'] || settings[:view] || :iso
      puts '[SeoulSpace Verify] Overlap Camera Warning'
      puts "Inspection Type: #{normalize_inspection_type(inspection_type)}"
      puts "Pair: #{paths.map(&:to_s).join(' ↔ ')}"
      puts "View: #{view}"
      puts 'Zoom: bounds'
      puts "Message: #{result[:message]}"
    end

    def bounding_box_selection_payload(model)
      return bounding_box_target_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      bounding_box = valid_bounding_box_target?(@bounding_box_target, model) ? @bounding_box_target[:entity] : nil
      modeling = valid_bounding_box_target?(@modeling_target, model) ? @modeling_target[:entity] : nil
      @bounding_box_target = nil unless bounding_box
      @modeling_target = nil unless modeling
      message = if !bounding_box
                  'Bounding Box Group을 지정하세요.'
                elsif bounding_box == modeling
                  'Bounding Box와 Modeling에는 서로 다른 Group을 지정하세요.'
                end
      {
        ok: message.nil?,
        inspection_type: 'bounding_box',
        model_filename: model_filename(model),
        building_type: ModelBuildingType.from_model(model),
        selection: bounding_box && entity_summary(bounding_box),
        targets: target_summaries(model),
        selections: {
          bounding_box: bounding_box && entity_summary(bounding_box),
          modeling: modeling && entity_summary(modeling)
        },
        message: message
      }
    end

    def bounding_box_target_error(message)
      model = Sketchup.active_model
      payload = model ? selection_payload(@inspection_type) : {
        inspection_type: @inspection_type,
        model_filename: model_filename(model),
        selections: { bounding_box: nil, modeling: nil },
        targets: { bounding_box: nil, modeling: nil, rm: nil }
      }
      payload.merge(ok: false, message: message)
    end

    def target_for(role)
      instance_variable_get("@#{role}_target")
    end

    def target_ancestor_path(role)
      @inspected_ancestor_path = target_for(role)[:ancestor_path]
    end

    def target_summaries(model)
      %w[modeling rm bounding_box].each_with_object({}) do |role, summaries|
        target = target_for(role)
        summaries[role.to_sym] = entity_summary(target[:entity]) if valid_bounding_box_target?(target, model)
      end
    end

    def invalidate_targets(model)
      invalidated = false
      %w[modeling rm bounding_box].each do |role|
        target = target_for(role)
        next unless target && !valid_bounding_box_target?(target, model)

        instance_variable_set("@#{role}_target", nil)
        invalidated = true
      end
      return unless invalidated

      cancel_modeling_inspection
      @inspected_root = nil
      @inspected_modeling_root = nil
      @inspected_bounding_box_paths = nil
      @inspected_ancestor_path = nil
      @inspection_rule_ids = nil
      @inspection_rule_ids_by_type.clear
      @inspection_overlap_scopes.clear
      @inspection_building_types.clear
    end

    def cleanup_tag_merge(root, model, entity_id)
      parent = find_tag_container_in_hierarchy(root, entity_id)
      raise '태그를 정리할 Group 또는 Component를 찾을 수 없습니다.' unless parent
      raise '잠긴 Group 또는 Component의 태그는 정리할 수 없습니다.' if locked_entity?(parent)

      children = tag_container_entities(parent).select { |entity| tag_container?(entity) }
      raise '정리할 하위 Group 또는 Component가 없습니다.' if children.empty?

      tagged_children = children.filter_map do |child|
        name = direct_tag_name(child)
        [child, name] unless name.empty?
      end
      parent_tag_name = direct_tag_name(parent)
      merge_tag_name = if parent_tag_name.empty?
                         names = tagged_children.map(&:last).uniq
                         names.first if names.one?
                       else
                         parent_tag_name
                       end
      raise '병합할 공통 태그를 확인할 수 없습니다.' unless merge_tag_name

      if parent_tag_name.empty?
        unless tagged_children.length == children.length && tagged_children.all? { |_child, name| name == merge_tag_name }
          raise '하위 Group의 태그 구성이 변경되어 정리할 수 없습니다.'
        end
      elsif tagged_children.any? { |_child, name| name != merge_tag_name }
        raise '상위 Group과 하위 Group의 태그가 달라 정리할 수 없습니다.'
      end

      targets = matching_tag_descendants(children, merge_tag_name)
      raise '정리할 중복 태그가 없습니다.' if targets.empty?
      if targets.any? { |child| locked_entity?(child) }
        raise '잠긴 하위 Group 또는 Component의 태그는 정리할 수 없습니다.'
      end
      unless ([parent] + targets).all? { |container| container.respond_to?(:layer=) }
        raise 'Group 또는 Component 태그를 변경할 수 없습니다.'
      end

      merge_tag = tagged_children.find { |_child, name| name == merge_tag_name }&.first&.layer
      default_tag = default_model_tag(model)
      raise '모델의 기본 태그를 찾을 수 없습니다.' unless default_tag
      raise '병합할 태그를 찾을 수 없습니다.' unless merge_tag

      parent.layer = merge_tag if parent_tag_name.empty?
      targets.each { |child| child.layer = default_tag }
      targets.length
    end

    def matching_tag_descendants(groups, tag_name)
      Array(groups).each_with_object([]) do |group, matches|
        next unless direct_tag_name(group) == tag_name

        matches << group
        children = tag_container_entities(group).select { |entity| tag_container?(entity) }
        matches.concat(matching_tag_descendants(children, tag_name))
      end
    end

    def find_tag_container_in_hierarchy(container, entity_id)
      return container if entity_identifier(container).to_s == entity_id.to_s

      tag_container_entities(container).each do |entity|
        next unless tag_container?(entity)

        found = find_tag_container_in_hierarchy(entity, entity_id)
        return found if found
      end
      nil
    end

    def tag_container?(entity)
      entity.respond_to?(:typename) && %w[Group ComponentInstance].include?(entity.typename.to_s)
    end

    def tag_container_entities(entity)
      return entity.entities.to_a if group?(entity) && entity.respond_to?(:entities)

      if entity.respond_to?(:typename) && entity.typename.to_s == 'ComponentInstance' &&
         entity.respond_to?(:definition)
        definition = entity.definition
        return definition.entities.to_a if definition&.respond_to?(:entities)
      end
      []
    rescue StandardError
      []
    end

    def direct_tag_name(entity)
      layer = entity.layer if entity.respond_to?(:layer)
      name = layer.name.to_s.strip if layer&.respond_to?(:name)
      return '' if name.nil? || name.empty? || %w[Untagged Layer0].include?(name)

      name
    end

    def build_tag_tree_for_issue(entities, mode)
      target = entities.last
      case mode
      when 'children'
        children = tag_tree_summary_nodes(
          ordered_tag_tree_children(target),
          entities,
          nil
        )
        build_tag_tree_chain(entities, [], children, target)
      when 'siblings'
        return build_tag_tree_chain(entities, [], nil, target) if entities.length < 2

        parent_entities = entities[0...-1]
        siblings = ordered_tag_tree_children(parent_entities.last)
        children = tag_tree_summary_nodes(siblings, parent_entities, target)
        build_tag_tree_chain(parent_entities, [], children, nil)
      when 'missing'
        tree = build_tag_tree_chain(entities, [], nil, target)
        terminal = tree
        terminal = terminal[:children].first while terminal[:children].any?
        terminal[:tag] = missing_tag_tree_badge
        tree
      when 'missing_children'
        children = tag_tree_summary_nodes(
          ordered_tag_tree_children(target),
          entities,
          nil
        )
        tree = build_tag_tree_chain(entities, [], children, target)
        terminal = tree
        (entities.length - 1).times { terminal = terminal[:children].first }
        terminal[:tag] = missing_tag_tree_badge
        tree
      else
        build_tag_tree_chain(entities, [], nil, target)
      end
    end

    def build_tag_tree_chain(entities, ancestor_ids, terminal_children, problem_entity)
      entity = entities.first
      current_ids = ancestor_ids + [entity_identifier(entity)]
      remaining = entities.drop(1)
      children = if remaining.empty?
                   terminal_children || []
                 else
                   [build_tag_tree_chain(remaining, current_ids, terminal_children, problem_entity)]
                 end
      build_tag_tree_node(
        entity,
        current_ids.join('.'),
        children,
        problem: entity.equal?(problem_entity)
      )
    end

    def tag_tree_summary_nodes(entities, parent_entities, problem_entity)
      grouped = entities.each_with_object({}) do |entity, groups|
        key = direct_tag_name(entity)
        groups[key] ||= []
        groups[key] << entity
      end
      parent_ids = parent_entities.map { |entity| entity_identifier(entity) }
      grouped.map do |tag_name, members|
        representative = members.first
        paths = members.map do |member|
          (parent_ids + [entity_identifier(member)]).join('.')
        end
        node = build_tag_tree_node(
          representative,
          paths.first,
          [],
          problem: members.include?(problem_entity)
        )
        extra_count = members.length - 1
        if extra_count.positive?
          node[:display_name] = "#{node[:display_name]} 외 #{extra_count}개"
          node[:summary_members] = members.zip(paths).map do |member, path|
            member_node = build_tag_tree_node(
              member,
              path,
              [],
              problem: member.equal?(problem_entity)
            )
            member_node[:direct_child_count] = 0
            member_node[:tag] = missing_tag_tree_badge if tag_name.empty?
            member_node
          end
        end
        node[:persistent_id_paths] = paths
        node[:direct_child_count] = 0
        node[:tag] = missing_tag_tree_badge if tag_name.empty?
        node
      end
    end

    def missing_tag_tree_badge
      {
        name: '태그 없음',
        color: 'rgb(96,96,96)',
        missing: true
      }
    end

    def build_tag_tree_node(entity, persistent_id_path, children, problem: false)
      definition = entity.definition if entity.respond_to?(:definition)
      component = entity.respond_to?(:typename) && entity.typename.to_s == 'ComponentInstance'
      name = entity.respond_to?(:name) ? entity.name.to_s : ''
      definition_name = component && definition&.respond_to?(:name) ? definition.name.to_s : nil
      display_name = if component
                       name.empty? ? 'Instance' : name
                     else
                       name.empty? ? 'Group' : name
                     end
      tag_name = direct_tag_name(entity)
      {
        id: entity_identifier(entity),
        name: name,
        display_name: display_name,
        definition_name: definition_name,
        type: component ? 'component' : 'group',
        solid: entity.respond_to?(:manifold?) && entity.manifold?,
        locked: locked_entity?(entity),
        problem: problem,
        persistent_id_paths: [persistent_id_path],
        direct_child_count: ordered_tag_tree_children(entity).length,
        tag: tag_name.empty? ? nil : { name: tag_name, color: tag_tree_color(entity) },
        children: children
      }
    end

    def same_entity_path?(first, second)
      first.length == second.length && first.zip(second).all? do |left, right|
        entity_identifier(left).to_s == entity_identifier(right).to_s
      end
    end

    def ordered_tag_tree_children(entity)
      tag_container_entities(entity)
        .select { |child| tag_container?(child) }
        .each_with_index
        .sort_by do |child, natural_index|
          if child.respond_to?(:get_attribute)
            child.get_attribute('ULOL_Tray', 'visual_order', natural_index)
          else
            natural_index
          end
        end
        .map(&:first)
    end

    def tag_tree_color(entity)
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

    def default_model_tag(model)
      return nil unless model&.respond_to?(:layers)

      layers = model.layers
      layers[0] || layers['Untagged'] || layers['Layer0']
    rescue StandardError
      nil
    end

    def locked_entity?(entity)
      entity.respond_to?(:locked?) && entity.locked?
    end

    def top_level_group?(entity, model)
      return false unless group?(entity) && model
      return entity.parent.equal?(model) if entity.respond_to?(:parent) && entity.parent
      return model.entities.to_a.include?(entity) if model.respond_to?(:entities)

      true
    end

    def valid_bounding_box_target?(target, model)
      target && target[:model].equal?(model) && valid_entity?(target[:entity]) &&
        top_level_group?(target[:entity], model)
    end

    def bounding_box_target_paths
      {
        bounding_box: @bounding_box_target[:ancestor_path],
        modeling: @modeling_target ? @modeling_target[:ancestor_path] : []
      }
    end

    def selected_inspection_rule_ids(rule_ids, type)
      if rule_ids.nil?
        inspection_rule_definitions(type).keys.map(&:to_s) - %w[rm_modeling_overlap door_contact tag]
      else
        Array(rule_ids).map(&:to_s).reject(&:empty?)
      end
    end

    def preflight_snapshot_matches?(expected, current)
      return false unless expected.is_a?(Hash)

      %i[inspection_type overlap_scope building_type selected_rule_ids target_signature preflight].all? do |key|
        expected[key] == current[key]
      end
    end

    def inspection_rule_definitions(type = @inspection_type)
      return UnusedItemsInspector::RULE_DEFINITIONS if type == 'unused'
      return BoundingBoxInspector::RULE_DEFINITIONS if type == 'bounding_box'

      ModelingInspector::RULE_DEFINITIONS
    end

    def normalize_inspection_type(inspection_type)
      candidate = inspection_type.to_s
      candidate = @inspection_type.to_s if candidate.empty?
      INSPECTION_TYPES.key?(candidate) ? candidate : 'modeling'
    end

    def normalize_overlap_scope(overlap_scope)
      overlap_scope.to_s == 'visible' ? 'visible' : 'all'
    end

    def normalize_building_type(building_type)
      value = building_type.to_s
      return 'public' if %w[public 공공기관 공공시설건물].include?(value)
      return 'subway' if %w[subway 지하철].include?(value)

      raise ArgumentError, '공간 구분을 선택하세요.'
    end

    def inspection_label(inspection_type = @inspection_type)
      INSPECTION_TYPES.fetch(normalize_inspection_type(inspection_type))
    end

    def group?(entity)
      entity.respond_to?(:typename) && entity.typename.to_s == 'Group'
    end

    def valid_entity?(entity)
      return false unless entity
      return entity.valid? if entity.respond_to?(:valid?)

      true
    rescue StandardError
      false
    end

    def selection_error(message)
      model = Sketchup.active_model
      {
        ok: false,
        message: message,
        model_filename: model_filename(model),
        building_type: ModelBuildingType.from_model(model)
      }
    end

    def model_filename(model)
      return '열린 모델 없음' unless model

      path = model.respond_to?(:path) ? model.path.to_s : ''
      path.empty? ? '저장되지 않은 모델' : File.basename(path.tr('\\', '/'))
    end

    def entity_name(entity)
      name = entity.respond_to?(:name) ? entity.name.to_s.strip : ''
      return name unless name.empty?

      "Group ##{entity_identifier(entity)}"
    end

    def entity_summary(entity)
      {
        name: entity_name(entity),
        entity_id: entity_identifier(entity)
      }
    end

    def entity_identifier(entity)
      return entity.persistent_id if entity.respond_to?(:persistent_id)
      return entity.entityID if entity.respond_to?(:entityID)

      entity.object_id
    end
  end
end
