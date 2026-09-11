# frozen_string_literal: true
# encoding: UTF-8

require_relative 'modeling_inspector'
require_relative 'modeling_material_service'
require_relative 'model_focus_service'

module SeoulSpaceVerify
  class Application
    def initialize(
      inspector = ModelingInspector.new,
      material_service = ModelingMaterialService.new,
      focus_service = ModelFocusService.new
    )
      @inspector = inspector
      @material_service = material_service
      @focus_service = focus_service
      @inspected_root = nil
      @inspection_session = nil
    end

    def refresh_selection
      cancel_modeling_inspection
      @inspected_root = nil
      selection_payload
    end

    def selection_payload
      selection = active_selection
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless selection
      return selection_error('SketchUp에서 Modeling Group 하나를 선택하세요.') if selection.empty?
      return selection_error('Modeling Group 하나만 선택해야 합니다.') unless selection.length == 1

      root = selection.first
      return selection_error('선택한 객체가 Group이 아닙니다.') unless group?(root)

      {
        ok: true,
        selection: {
          name: entity_name(root),
          entity_id: entity_identifier(root)
        }
      }
    rescue StandardError => e
      selection_error("선택 항목을 확인할 수 없습니다: #{e.message}")
    end

    def inspect_selected_group
      selection_state = selection_payload
      return selection_state unless selection_state[:ok]

      root = active_selection.first
      result = @inspector.inspect(root, active_instance_path)
      @inspected_root = root
      result
    rescue StandardError => e
      {
        ok: false,
        message: "Modeling 점검 중 오류가 발생했습니다: #{e.message}"
      }
    end

    def start_selected_group_inspection
      @inspected_root = nil
      selection_state = selection_payload
      return selection_state unless selection_state[:ok]

      root = active_selection.first
      @inspection_session = @inspector.begin_inspection(root, active_instance_path)
      @inspected_root = root
      {
        ok: true,
        root: selection_state[:selection],
        total: @inspection_session.total_steps,
        solid_count: @inspection_session.solid_count
      }
    rescue StandardError => e
      @inspection_session = nil
      @inspected_root = nil
      {
        ok: false,
        message: "Modeling 점검을 준비하는 중 오류가 발생했습니다: #{e.message}"
      }
    end

    def advance_modeling_inspection
      session = @inspection_session
      return selection_error('진행 중인 Modeling 점검이 없습니다.') unless session

      payload = session.advance
      @inspection_session = nil if payload[:completed]
      payload
    rescue StandardError => e
      @inspection_session = nil
      {
        ok: false,
        completed: true,
        message: "Modeling 점검 중 오류가 발생했습니다: #{e.message}"
      }
    end

    def cancel_modeling_inspection
      @inspection_session = nil
    end

    def remove_edge_materials
      perform_material_operation('Remove Modeling Edge Materials') do |root|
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

      focus_service.focus(model, persistent_id_path)
    end

    def restore_model_focus
      focus_service.restore
    end

    private

    def perform_material_operation(operation_name)
      return selection_error('점검이 완료된 후 Material을 수정하세요.') if @inspection_session

      root = @inspected_root
      return selection_error('먼저 Modeling Group 점검을 실행하세요.') unless valid_entity?(root)

      model = Sketchup.active_model
      return selection_error('SketchUp 모델이 열려 있지 않습니다.') unless model

      focus_service.restore
      operation_started = false
      model.start_operation(operation_name, true)
      operation_started = true
      details = yield(root)
      model.commit_operation
      operation_started = false

      {
        ok: true,
        inspection: @inspector.inspect(root, inspected_ancestor_path)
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

    def active_instance_path
      model = Sketchup.active_model
      @inspected_ancestor_path = model&.active_path&.to_a || []
    end

    def inspected_ancestor_path
      @inspected_ancestor_path || []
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
