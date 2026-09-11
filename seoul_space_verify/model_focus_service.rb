# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  class ModelFocusService
    HIDE_REST_OF_MODEL_KEY = 'InactiveHidden'.freeze

    def focus(model, persistent_id_path)
      return error('Focus할 Group 경로가 없습니다.') if persistent_id_path.to_s.empty?

      remember_state(model)
      instance_path = model.instance_path_from_pid_path(persistent_id_path.to_s)
      unless instance_path
        restore
        return error('Focus할 Group을 찾을 수 없습니다.')
      end

      model.active_path = instance_path
      model.rendering_options[HIDE_REST_OF_MODEL_KEY] = true

      { ok: true }
    rescue StandardError => e
      restore
      error("Group Focus 중 오류가 발생했습니다: #{e.message}")
    end

    def restore
      return { ok: true, restored: false } unless @model

      model = @model
      original_path = @original_active_path
      original_hidden = @original_inactive_hidden
      original_selection = @original_selection
      clear_state

      model.active_path = original_path
      model.rendering_options[HIDE_REST_OF_MODEL_KEY] = original_hidden
      restore_selection(model, original_selection)

      { ok: true, restored: true }
    rescue StandardError => e
      clear_state
      error("Model Focus 복원 중 오류가 발생했습니다: #{e.message}")
    end

    private

    def remember_state(model)
      return if @model.equal?(model)

      restore if @model
      @model = model
      @original_active_path = duplicate_path(model.active_path)
      @original_inactive_hidden = model.rendering_options[HIDE_REST_OF_MODEL_KEY]
      @original_selection = model.selection.to_a
    end

    def duplicate_path(path)
      path ? path.to_a.dup : nil
    end

    def restore_selection(model, entities)
      return unless model.respond_to?(:selection)

      valid_entities = Array(entities).select { |entity| valid_entity?(entity) }
      model.selection.clear
      model.selection.add(valid_entities) unless valid_entities.empty?
    end

    def valid_entity?(entity)
      return entity.valid? if entity.respond_to?(:valid?)

      true
    rescue StandardError
      false
    end

    def clear_state
      @model = nil
      @original_active_path = nil
      @original_inactive_hidden = nil
      @original_selection = nil
    end

    def error(message)
      { ok: false, message: message }
    end
  end
end
