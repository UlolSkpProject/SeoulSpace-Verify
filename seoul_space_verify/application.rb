# frozen_string_literal: true
# encoding: UTF-8

require_relative 'modeling_inspector'
require_relative 'modeling_material_service'
require_relative 'model_focus_service'
require_relative 'overlap_overlay'

module SeoulSpaceVerify
  class Application
    INSPECTION_TYPES = {
      'modeling' => 'Modeling',
      'rm' => 'RM'
    }.freeze

    def initialize(
      inspector = ModelingInspector.new,
      material_service = ModelingMaterialService.new,
      focus_service = ModelFocusService.new,
      overlay_service = OverlapOverlayService.new
    )
      @inspector = inspector
      @material_service = material_service
      @focus_service = focus_service
      @overlay_service = overlay_service
      @inspected_root = nil
      @inspection_session = nil
      @inspection_type = 'modeling'
    end

    def refresh_selection(inspection_type = nil)
      cancel_modeling_inspection
      overlay_service.clear
      focus_service.restore
      @inspection_type = normalize_inspection_type(inspection_type)
      @inspected_root = nil
      @inspection_rule_ids = nil
      selection_payload(@inspection_type)
    end

    def selection_payload(inspection_type = nil)
      type = normalize_inspection_type(inspection_type)
      label = inspection_label(type)
      selection = active_selection
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless selection
      return selection_error("SketchUp에서 #{label} Group 하나를 선택하세요.") if selection.empty?
      return selection_error("#{label} Group 하나만 선택해야 합니다.") unless selection.length == 1

      root = selection.first
      return selection_error('선택한 객체가 Group이 아닙니다.') unless group?(root)

      {
        ok: true,
        inspection_type: type,
        selection: {
          name: entity_name(root),
          entity_id: entity_identifier(root)
        }
      }
    rescue StandardError => e
      selection_error("선택 항목을 확인할 수 없습니다: #{e.message}")
    end

    def inspect_selected_group(inspection_type = nil)
      @inspection_type = normalize_inspection_type(inspection_type)
      selection_state = selection_payload(@inspection_type)
      return selection_state unless selection_state[:ok]

      root = active_selection.first
      result = @inspector.inspect(root, active_instance_path, nil, @inspection_type)
      @inspected_root = root
      @inspection_rule_ids = nil
      result
    rescue StandardError => e
      {
        ok: false,
        message: "#{inspection_label} 점검 중 오류가 발생했습니다: #{e.message}"
      }
    end

    def start_selected_group_inspection(rule_ids = nil, inspection_type = nil)
      @inspection_type = normalize_inspection_type(inspection_type)
      @inspected_root = nil
      selection_state = selection_payload(@inspection_type)
      return selection_state unless selection_state[:ok]

      selected_rule_ids = if rule_ids.nil?
                            ModelingInspector::RULE_DEFINITIONS.keys.map(&:to_s)
                          else
                            Array(rule_ids).map(&:to_s).reject(&:empty?)
                          end
      return selection_error('점검할 항목을 하나 이상 선택하세요.') if selected_rule_ids.empty?

      root = active_selection.first
      @inspection_session = @inspector.begin_inspection(
        root,
        active_instance_path,
        selected_rule_ids,
        @inspection_type
      )
      @inspected_root = root
      @inspection_rule_ids = selected_rule_ids
      {
        ok: true,
        root: selection_state[:selection],
        total: @inspection_session.total_steps,
        solid_count: @inspection_session.solid_count,
        overlap_pair_count: @inspection_session.overlap_pair_count,
        selected_rule_ids: selected_rule_ids,
        inspection_type: @inspection_type
      }
    rescue StandardError => e
      @inspection_session = nil
      @inspected_root = nil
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
      @inspection_session = nil
      {
        ok: false,
        completed: true,
        message: "#{inspection_label} 점검 중 오류가 발생했습니다: #{e.message}"
      }
    end

    def cancel_modeling_inspection
      @inspection_session = nil
    end

    def remove_edge_materials
      perform_material_operation("Remove #{inspection_label} Edge Materials") do |root|
        removed_count = material_service.remove_edge_materials(root)
        {
          removed_count: removed_count,
          message: "Edge #{removed_count}개의 Material을 기본 재질로 변경했습니다."
        }
      end
    end

    def remove_back_face_material(entity_id)
      perform_material_operation('Remove BackFace Material') do |root|
        removed_count = material_service.remove_back_material(root, entity_id)
        {
          removed_count: removed_count,
          message: "BackFace Material #{removed_count}개를 제거했습니다."
        }
      end
    end

    def remove_all_back_face_materials
      perform_material_operation('Remove All BackFace Materials') do |root|
        removed_count = material_service.remove_unnecessary_back_materials(root)
        {
          removed_count: removed_count,
          message: "불필요한 BackFace Material #{removed_count}개를 제거했습니다."
        }
      end
    end

    def inherit_group_material(entity_id)
      perform_material_operation('Inherit Group Material') do |root|
        result = material_service.inherit_group_material(root, entity_id)
        result.merge(
          message: inheritance_message(result)
        )
      end
    end

    def inherit_all_group_materials
      perform_material_operation('Inherit All Group Materials') do |root|
        result = material_service.inherit_all_group_materials(root)
        result.merge(
          message: inheritance_message(result)
        )
      end
    end


    def focus_model_group(persistent_id_path)
      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      overlay_service.clear
      focus_service.focus(model, persistent_id_path)
    end

    def focus_model_groups(persistent_id_paths)
      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      overlay_service.clear
      focus_result = focus_service.focus_pair(model, persistent_id_paths)
      return focus_result unless focus_result[:ok]

      entity_ids = Array(persistent_id_paths).map { |path| path.to_s.split('.').last }
      geometry = @inspector.overlap_geometry(entity_ids) if @inspector.respond_to?(:overlap_geometry)
      return focus_result.merge(overlay: false) unless geometry

      overlay_result = overlay_service.show(model, geometry)
      return focus_result.merge(overlay: true) if overlay_result[:ok]

      focus_result.merge(overlay: false, overlay_warning: overlay_result[:message])
    end

    def restore_model_focus
      overlay_service.clear
      focus_service.restore
    end

    private

    def perform_material_operation(operation_name)
      return selection_error('점검이 완료된 후 Material을 수정하세요.') if @inspection_session

      root = @inspected_root
      return selection_error("먼저 #{inspection_label} Group 점검을 실행하세요.") unless valid_entity?(root)

      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      overlay_service.clear
      focus_service.restore
      operation_started = false
      model.start_operation(operation_name, true)
      operation_started = true
      details = yield(root)
      model.commit_operation
      operation_started = false

      inspection = if @inspection_rule_ids
                     @inspector.inspect(
                       root,
                       inspected_ancestor_path,
                       @inspection_rule_ids,
                       @inspection_type
                     )
                   else
                     @inspector.inspect(root, inspected_ancestor_path, nil, @inspection_type)
                   end

      {
        ok: true,
        inspection: inspection
      }.merge(details)
    rescue StandardError => e
      model.abort_operation if operation_started && model&.respond_to?(:abort_operation)
      {
        ok: false,
        message: "Material 수정 중 오류가 발생했습니다: #{e.message}"
      }
    end

    def inheritance_message(result)
      "Group Material #{result[:cleared_groups]}개를 해제하고 " \
        "FrontFace #{result[:painted_faces]}개, " \
        "BackFace #{result[:painted_back_faces]}개에 상속했습니다."
    end

    def material_service
      @material_service ||= ModelingMaterialService.new
    end

    def focus_service
      @focus_service ||= ModelFocusService.new
    end

    def overlay_service
      @overlay_service ||= OverlapOverlayService.new
    end

    def active_instance_path
      model = Sketchup.active_model
      @inspected_ancestor_path = model&.active_path&.to_a || []
    end

    def inspected_ancestor_path
      @inspected_ancestor_path || []
    end

    def normalize_inspection_type(inspection_type)
      candidate = inspection_type.to_s
      candidate = @inspection_type.to_s if candidate.empty?
      INSPECTION_TYPES.key?(candidate) ? candidate : 'modeling'
    end

    def inspection_label(inspection_type = @inspection_type)
      INSPECTION_TYPES.fetch(normalize_inspection_type(inspection_type))
    end

    def active_selection
      model = Sketchup.active_model
      model&.selection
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
      { ok: false, message: message }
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
  end
end
