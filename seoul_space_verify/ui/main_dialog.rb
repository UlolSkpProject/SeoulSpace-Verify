# frozen_string_literal: true
# encoding: UTF-8

require 'json'

module SeoulSpaceVerify
  module UI
    class MainDialog
      WIDTH = 980
      HEIGHT = 700
      MIN_WIDTH = 760
      MIN_HEIGHT = 500

      def initialize(application)
        @application = application
        @dialog = nil
        @inspection_timer_id = nil
        @inspection_generation = 0
        @preparation_request_id = 0
        @pending_preparation = nil
      end

      def show
        if visible?
          @dialog.bring_to_front
          return
        end

        dialog.show
      end

      def close
        @pending_preparation = nil
        cancel_inspection
        @application.restore_model_focus
        @application.clear_inspection_session
        @dialog.close if visible?
        @dialog = nil
      end

      private

      def dialog
        @dialog ||= build_dialog
      end

      def build_dialog
        dlg = ::UI::HtmlDialog.new(
          dialog_title: EXTENSION_NAME,
          preferences_key: 'ULOL.SeoulSpaceVerify.MainDialog',
          scrollable: true,
          resizable: true,
          width: WIDTH,
          height: HEIGHT,
          min_width: MIN_WIDTH,
          min_height: MIN_HEIGHT,
          style: ::UI::HtmlDialog::STYLE_DIALOG
        )
        dlg.set_file(File.join(__dir__, 'main', 'index.html'))
        dlg.add_action_callback('domReady') { push_selection }
        dlg.add_action_callback('groupTargetOptions') do |_context, role, inspection_type|
          execute('receiveGroupTargetOptions', @application.group_target_options(role, inspection_type))
        end
        dlg.add_action_callback('chooseGroupTarget') do |_context, role, entity_id, inspection_type|
          cancel_inspection
          execute(
            'receiveGroupTargetSelection',
            @application.choose_group_target(role, entity_id, inspection_type)
          )
        end
        dlg.add_action_callback('clearGroupTarget') do |_context, role, inspection_type|
          cancel_inspection
          execute(
            'receiveGroupTargetSelection',
            @application.clear_group_target(role, inspection_type)
          )
        end
        dlg.add_action_callback('runModelingInspection') do |_context, rule_ids, inspection_type, overlap_scope,
                                                            building_type, reset_session|
          push_inspection(rule_ids, inspection_type, overlap_scope, building_type, reset_session)
        end
        dlg.add_action_callback('confirmInspectionPreparation') do |_context, request_id|
          confirm_inspection_preparation(request_id)
        end
        dlg.add_action_callback('cancelInspectionPreparation') do |_context, request_id|
          cancel_inspection_preparation(request_id)
        end
        dlg.add_action_callback('cancelModelingInspection') do
          execute('renderInspectionCancelled', cancel_inspection)
        end
        dlg.add_action_callback('removeEdgeMaterials') do |_context, inspection_type|
          material_action(@application.remove_edge_materials(inspection_type))
        end
        dlg.add_action_callback('disableSoftEdges') do |_context, inspection_type|
          material_action(@application.disable_soft_edges(inspection_type))
        end
        dlg.add_action_callback('removeUnnecessaryEdges') do |_context, inspection_type|
          material_action(@application.remove_unnecessary_edges(inspection_type))
        end
        dlg.add_action_callback('attemptDoorAdjacencyRepair') do |_context, inspection_type, entity_ids|
          material_action(@application.attempt_door_adjacency_repair(inspection_type, entity_ids))
        end
        dlg.add_action_callback('removeBoundingBoxMaterials') do |_context, inspection_type|
          material_action(@application.remove_bounding_box_materials(inspection_type))
        end
        dlg.add_action_callback('removeUnusedItems') do |_context, kind, entity_ids, inspection_type|
          material_action(@application.remove_unused_items(kind, entity_ids, inspection_type))
        end
        dlg.add_action_callback('assignBoundingBoxTag') do
          material_action(@application.assign_bounding_box_tag)
        end
        dlg.add_action_callback('moveBoundingBoxToOrigin') do
          execute('renderGroupMoveAction', @application.move_bounding_box_to_origin)
        end
        dlg.add_action_callback('splitDisconnectedSolid') do |_context, entity_id, inspection_type|
          material_action(@application.split_disconnected_solid(entity_id, inspection_type))
        end
        dlg.add_action_callback('splitAllDisconnectedSolids') do |_context, inspection_type|
          material_action(@application.split_all_disconnected_solids(inspection_type))
        end
        dlg.add_action_callback('reverseAllReversedFaces') do |_context, inspection_type, entity_ids|
          material_action(@application.reverse_all_reversed_faces(inspection_type, entity_ids))
        end
        dlg.add_action_callback('removeBackFaceMaterial') do |_context, entity_id, inspection_type|
          material_action(@application.remove_back_face_material(entity_id, inspection_type))
        end
        dlg.add_action_callback('removeAllBackFaceMaterials') do |_context, inspection_type, entity_ids|
          material_action(@application.remove_all_back_face_materials(inspection_type, entity_ids))
        end
        dlg.add_action_callback('copyMissingBackFaceMaterialsFromFront') do |_context, inspection_type, entity_ids|
          material_action(@application.copy_missing_back_face_materials_from_front(inspection_type, entity_ids))
        end
        dlg.add_action_callback('inheritGroupMaterial') do |_context, entity_id, inspection_type|
          material_action(@application.inherit_group_material(entity_id, inspection_type))
        end
        dlg.add_action_callback('inheritAllGroupMaterials') do |_context, inspection_type|
          material_action(@application.inherit_all_group_materials(inspection_type))
        end
        dlg.add_action_callback('cleanupTagMerges') do |_context, inspection_type, entity_ids|
          material_action(@application.cleanup_tag_merges(inspection_type, entity_ids))
        end
        dlg.add_action_callback('tagTree') do |_context, persistent_id_path, mode|
          execute('renderTagTree', @application.tag_tree(persistent_id_path, mode))
        end
        dlg.add_action_callback('selectTagTreeEntities') do |_context, persistent_id_paths|
          execute(
            'renderTagTreeSelection',
            @application.select_tag_tree_entities(persistent_id_paths)
          )
        end
        dlg.add_action_callback('focusEntities') do |_context, options_json, inspection_type|
          focus_entities(options_json, inspection_type)
        end
        dlg.add_action_callback('restoreModelFocus') { restore_model_focus }
        dlg.add_action_callback('closeDialog') { close }
        dlg.set_on_closed do
          @pending_preparation = nil
          cancel_inspection
          @application.restore_model_focus
          @application.clear_inspection_session
          @dialog = nil
        end
        dlg
      end

      def push_selection(inspection_type = 'modeling')
        @pending_preparation = nil
        cancel_inspection
        execute('renderSelection', @application.selection_payload(inspection_type))
      end

      def push_inspection(
        rule_ids,
        inspection_type = 'modeling',
        overlap_scope = 'all',
        building_type = nil,
        reset_session = true
      )
        @pending_preparation = nil
        args = [rule_ids, inspection_type, overlap_scope, building_type, reset_session]
        preflight = @application.preflight_selected_group_inspection(*args.first(4))
        process_inspection_preflight(args, preflight)
      end

      def process_inspection_preflight(args, preflight, retried = false)
        unless preflight[:ok]
          execute('renderInspectionPreparationError', preflight)
          return
        end

        if preflight.dig(:preflight, :required)
          @preparation_request_id += 1
          @pending_preparation = { id: @preparation_request_id, args: args, snapshot: preflight }
          execute('renderInspectionPreparationPreflight', preflight.merge(request_id: @preparation_request_id))
          return
        end

        start_preflighted_inspection(args, preflight, retried)
      end

      def confirm_inspection_preparation(request_id)
        pending = @pending_preparation
        return unless pending && pending[:id] == request_id.to_i

        @pending_preparation = nil
        start_preflighted_inspection(pending[:args], pending[:snapshot])
      end

      def cancel_inspection_preparation(request_id)
        pending = @pending_preparation
        @pending_preparation = nil if pending && pending[:id] == request_id.to_i
      end

      def start_preflighted_inspection(args, preflight, retried = false)
        payload = @application.start_selected_group_inspection(*args, expected_preflight: preflight)
        if payload[:preflight_changed]
          if retried
            execute('renderInspectionPreparationError', {
              ok: false,
              preflight_error: true,
              message: '검사 준비 대상이 연속적으로 변경되었습니다. 다시 점검을 실행하세요.'
            })
          else
            refreshed = payload.reject { |key, _value| %i[preflight_changed message].include?(key) }
            process_inspection_preflight(args, refreshed.merge(ok: true), true)
          end
          return
        end
        if payload[:preflight_error]
          execute('renderInspectionPreparationError', payload)
          return
        end
        unless payload[:ok]
          execute('renderInspection', payload)
          return
        end

        @inspection_generation += 1
        if @inspection_timer_id
          ::UI.stop_timer(@inspection_timer_id)
          @inspection_timer_id = nil
        end
        execute('renderInspectionStart', payload)
        schedule_inspection_step(@inspection_generation)
      end

      def schedule_inspection_step(generation)
        @inspection_timer_id = ::UI.start_timer(0.01, false) do
          @inspection_timer_id = nil
          next unless generation == @inspection_generation && visible?

          payload = @application.advance_modeling_inspection
          execute('renderInspectionProgress', payload)
          schedule_inspection_step(generation) if payload[:ok] && !payload[:completed]
        end
      end

      def cancel_inspection
        @inspection_generation += 1
        begin
          ::UI.stop_timer(@inspection_timer_id) if @inspection_timer_id
        rescue StandardError
          nil
        ensure
          @inspection_timer_id = nil
        end
        @application.cancel_modeling_inspection
      end

      def material_action(payload)
        execute('renderMaterialAction', payload)
      end

      def focus_entities(options_json, inspection_type = nil)
        options = JSON.parse(options_json.to_s)
        execute('renderFocusResult', @application.focus_entities(options, inspection_type))
      rescue JSON::ParserError => e
        execute('renderFocusResult', { ok: false, message: "Focus 옵션을 읽을 수 없습니다: #{e.message}" })
      end

      def restore_model_focus
        execute('renderFocusResult', @application.restore_model_focus)
      end

      def execute(function_name, payload)
        return unless visible?

        @dialog.execute_script(
          "window.SeoulSpaceVerify.#{function_name}(#{JSON.generate(payload)})"
        )
      end

      def visible?
        @dialog && @dialog.visible?
      rescue StandardError
        false
      end
    end
  end
end
