# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  class ModelFocusService
    HIDE_REST_OF_MODEL_KEY = 'InactiveHidden'.freeze
    DRAW_HIDDEN_KEYS = %w[DrawHiddenGeometry DrawHiddenObjects].freeze

    def focus(model, persistent_id_path)
      return error('Focus할 Group 경로가 없습니다.') if persistent_id_path.to_s.empty?

      remember_state(model)
      reset_current_focus(model)
      instance_path = model.instance_path_from_pid_path(persistent_id_path.to_s)
      unless instance_path
        restore
        return error('Focus할 Group을 찾을 수 없습니다.')
      end

      model.active_path = instance_path

      { ok: true }
    rescue StandardError => e
      restore
      error("Group Focus 중 오류가 발생했습니다: #{e.message}")
    end

    def focus_pair(model, persistent_id_paths)
      paths = Array(persistent_id_paths).map(&:to_s).reject(&:empty?).uniq
      return error('Focus할 Solid Group 경로가 부족합니다.') if paths.length < 2

      remember_state(model)
      reset_current_focus(model)
      instance_paths = paths.map { |path| model.instance_path_from_pid_path(path) }
      if instance_paths.any?(&:nil?)
        restore
        return error('Focus할 Solid Group을 찾을 수 없습니다.')
      end

      entity_paths = instance_paths.map(&:to_a)
      if entity_paths.any?(&:empty?)
        restore
        return error('Focus할 Solid Group 경로가 올바르지 않습니다.')
      end

      isolate_paths(model, entity_paths)
      zoom_targets(model, entity_paths.map(&:last))

      { ok: true }
    rescue StandardError => e
      restore
      error("Solid Group Focus 중 오류가 발생했습니다: #{e.message}")
    end

    def restore
      return { ok: true, restored: false } unless @model

      model = @model
      original_path = @original_active_path
      original_hidden = @original_inactive_hidden
      original_selection = @original_selection
      restore_pair_visibility(model)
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
      @pair_hidden_states = []
      @pair_layer_states = []
      @pair_rendering_states = {}
    end

    def reset_current_focus(model)
      restore_pair_visibility(model)
      model.active_path = duplicate_path(@original_active_path)
      model.rendering_options[HIDE_REST_OF_MODEL_KEY] = @original_inactive_hidden
    end

    def isolate_paths(model, entity_paths)
      model.active_path = duplicate_path(@original_active_path)
      model.rendering_options[HIDE_REST_OF_MODEL_KEY] = @original_inactive_hidden

      keep_children = Hash.new { |hash, parent| hash[parent] = [] }
      entity_paths.each do |path|
        path.each_cons(2) { |parent, child| keep_children[parent] << child }
      end

      hide_except(model.entities, entity_paths.map(&:first))
      keep_children.each do |parent, children|
        hide_except(contained_entities(parent), children)
      end
      entity_paths.flatten.uniq.each { |entity| show_entity(entity) }
      disable_hidden_geometry_display(model)
      model.selection.clear if model.respond_to?(:selection)
    end

    def hide_except(entities, kept_entities)
      kept = Array(kept_entities)
      Array(entities&.to_a).each do |entity|
        next if kept.include?(entity)

        set_hidden(entity, true)
      end
    end

    def contained_entities(entity)
      return entity.entities if entity.respond_to?(:entities)

      definition = entity.definition if entity.respond_to?(:definition)
      definition.entities if definition&.respond_to?(:entities)
    end

    def show_entity(entity)
      set_hidden(entity, false)
      layer = entity.layer if entity.respond_to?(:layer)
      return unless layer&.respond_to?(:visible?) && layer.respond_to?(:visible=)
      return if @pair_layer_states.any? { |candidate, _visible| candidate.equal?(layer) }

      @pair_layer_states << [layer, layer.visible?]
      layer.visible = true
    end

    def set_hidden(entity, hidden)
      return unless entity.respond_to?(:hidden?) && entity.respond_to?(:hidden=)
      return unless valid_entity?(entity)

      unless @pair_hidden_states.any? { |candidate, _value| candidate.equal?(entity) }
        @pair_hidden_states << [entity, entity.hidden?]
      end
      entity.hidden = hidden
    end

    def disable_hidden_geometry_display(model)
      options = model.rendering_options
      DRAW_HIDDEN_KEYS.each do |key|
        next unless options.respond_to?(:keys) && options.keys.include?(key)

        @pair_rendering_states[key] = options[key]
        options[key] = false
      end
    end

    def restore_pair_visibility(model)
      Array(@pair_hidden_states).reverse_each do |entity, hidden|
        entity.hidden = hidden if valid_entity?(entity)
      end
      Array(@pair_layer_states).reverse_each do |layer, visible|
        layer.visible = visible if valid_entity?(layer)
      end
      (@pair_rendering_states || {}).each do |key, value|
        model.rendering_options[key] = value
      end
      @pair_hidden_states = []
      @pair_layer_states = []
      @pair_rendering_states = {}
    end

    def zoom_targets(model, targets)
      return unless model.respond_to?(:active_view)

      model.active_view.zoom(targets)
      model.active_view.invalidate if model.active_view.respond_to?(:invalidate)
    rescue StandardError
      nil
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
      @pair_hidden_states = nil
      @pair_layer_states = nil
      @pair_rendering_states = nil
    end

    def error(message)
      { ok: false, message: message }
    end
  end
end
