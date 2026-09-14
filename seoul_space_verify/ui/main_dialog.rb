# frozen_string_literal: true
# encoding: UTF-8

require 'json'

module SeoulSpaceVerify
  module UI
    class MainDialog
      WIDTH = 780
      HEIGHT = 580
      MIN_WIDTH = 680
      MIN_HEIGHT = 480

      def initialize(application)
        @application = application
        @dialog = nil
        @inspection_timer_id = nil
        @inspection_generation = 0
      end

      def show
        if visible?
          @dialog.bring_to_front
          return
        end

        dialog.show
      end

      def close
        cancel_inspection
        @application.restore_model_focus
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
        dlg.add_action_callback('refreshSelection') do |_context, inspection_type|
          push_selection(inspection_type)
        end
        dlg.add_action_callback('runModelingInspection') do |_context, rule_ids, inspection_type|
          push_inspection(rule_ids, inspection_type)
        end
        dlg.add_action_callback('removeEdgeMaterials') { remove_edge_materials }
        dlg.add_action_callback('removeBackFaceMaterial') do |_context, entity_id|
          material_action(@application.remove_back_face_material(entity_id))
        end
        dlg.add_action_callback('removeAllBackFaceMaterials') do
          material_action(@application.remove_all_back_face_materials)
        end
        dlg.add_action_callback('inheritGroupMaterial') do |_context, entity_id|
          material_action(@application.inherit_group_material(entity_id))
        end
        dlg.add_action_callback('inheritAllGroupMaterials') do
          material_action(@application.inherit_all_group_materials)
        end
        dlg.add_action_callback('focusModelGroup') do |_context, persistent_id_path|
          focus_model_group(persistent_id_path)
        end
        dlg.add_action_callback('focusModelGroups') do |_context, persistent_id_paths|
          focus_model_groups(persistent_id_paths)
        end
        dlg.add_action_callback('restoreModelFocus') { restore_model_focus }
        dlg.add_action_callback('closeDialog') { close }
        dlg.set_on_closed do
          cancel_inspection
          @application.restore_model_focus
          @dialog = nil
        end
        dlg
      end

      def push_selection(inspection_type = 'modeling')
        cancel_inspection
        execute('renderSelection', @application.refresh_selection(inspection_type))
      end

      def push_inspection(rule_ids, inspection_type = 'modeling')
        cancel_inspection
        payload = @application.start_selected_group_inspection(rule_ids, inspection_type)
        unless payload[:ok]
          execute('renderInspection', payload)
          return
        end

        execute('renderInspectionStart', payload)
        generation = @inspection_generation
        schedule_inspection_step(generation)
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
        if @inspection_timer_id
          ::UI.stop_timer(@inspection_timer_id)
          @inspection_timer_id = nil
        end
      rescue StandardError
        @inspection_timer_id = nil
      ensure
        @application.cancel_modeling_inspection
      end

      def remove_edge_materials
        material_action(@application.remove_edge_materials)
      end

      def material_action(payload)
        execute('renderMaterialAction', payload)
      end

      def focus_model_group(persistent_id_path)
        execute(
          'renderFocusResult',
          @application.focus_model_group(persistent_id_path)
        )
      end

      def focus_model_groups(persistent_id_paths)
        execute(
          'renderFocusResult',
          @application.focus_model_groups(persistent_id_paths)
        )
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
