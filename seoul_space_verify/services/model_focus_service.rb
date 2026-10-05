# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  class ModelFocusService
    HIDE_REST_OF_MODEL_KEY = 'InactiveHidden'.freeze
    DRAW_HIDDEN_OBJECT_KEYS = %w[ROPDrawHiddenObjects DrawHiddenObjects].freeze
    DRAW_HIDDEN_GEOMETRY_KEYS = %w[ROPDrawHiddenGeometry DrawHiddenGeometry].freeze
    XRAY_KEY = 'ModelTransparency'.freeze
    CAMERA_FRAME_MARGIN = 1.25
    MIN_CAMERA_DISTANCE = 1.0e-4

    def initialize(action_sender: nil)
      @action_sender = action_sender
    end

    def focus_entities(model, options)
      settings = symbolize_keys(options)
      path_cache = {}
      visible_paths = resolve_paths(model, settings[:visible_paths], path_cache)
      return error('표시할 Entity 경로가 없습니다.') if visible_paths.empty?

      remember_state(model)
      reset_current_focus(model)
      isolate_paths(model, visible_paths, xray: truthy?(settings[:xray])) if truthy?(settings.fetch(:hide_others, true))
      if truthy?(settings[:reveal_visible_subtrees])
        Array(visible_paths).each { |path| show_instance_subtree(path.last) }
      end

      active_path = resolve_active_path(model, settings, visible_paths, path_cache)
      model.active_path = active_path
      if truthy?(settings.fetch(:hide_others, true))
        set_focus_rendering_options(model, DRAW_HIDDEN_OBJECT_KEYS, false)
        set_focus_rendering_options(model, DRAW_HIDDEN_GEOMETRY_KEYS, false)
      end

      selection = resolve_selection(model, settings, visible_paths, path_cache)
      selection.each { |entity| show_entity(entity) }
      model.selection.clear if model.respond_to?(:selection)
      model.selection.add(selection) if model.respond_to?(:selection) && !selection.empty?

      frame_paths = resolve_paths(model, settings[:frame_paths], path_cache)
      frame_paths = visible_paths if frame_paths.empty?
      apply_camera(model, settings, frame_paths)
      { ok: true }
    rescue StandardError => e
      restore
      error("Model Focus 중 오류가 발생했습니다: #{e.message}")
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

    def symbolize_keys(value)
      return {} unless value.respond_to?(:each_pair)

      value.each_pair.each_with_object({}) { |(key, entry), result| result[key.to_sym] = entry }
    end

    def truthy?(value)
      value == true || value.to_s == 'true'
    end

    def resolve_paths(model, paths, cache = {})
      Array(paths).map(&:to_s).reject(&:empty?).uniq.map do |path|
        entities = cache[path]
        unless entities
          instance_path = model.instance_path_from_pid_path(path)
          entities = instance_path.to_a if instance_path&.respond_to?(:to_a)
          cache[path] = entities if entities
        end
        raise ArgumentError, "Entity 경로를 찾을 수 없습니다: #{path}" if entities.nil? || entities.empty?

        entities
      end
    end

    def resolve_active_path(model, settings, visible_paths, cache)
      value = settings[:active_path].to_s
      return duplicate_path(@original_active_path) if value.empty? || value == 'keep'
      return visible_paths.first.dup if value == 'visible'
      return visible_paths.first[0...-1] if value == 'parent'
      if value == 'selection_parent'
        selection_paths = resolve_paths(model, settings[:selection_paths], cache)
        return selection_paths.first[0...-1] unless selection_paths.empty?
      end

      resolve_paths(model, [value], cache).first
    end

    def resolve_selection(model, settings, visible_paths, cache)
      selected = resolve_paths(model, settings[:selection_paths], cache).map(&:last)
      selected.concat(visible_paths.map(&:last)) if truthy?(settings[:select_visibles])
      ids = Array(settings[:selection_entity_ids]).map(&:to_s).reject(&:empty?).uniq
      resolved_ids = active_entities_by_id(model, ids)
      resolved_ids.concat(ids.filter_map { |id| find_entity(model, id) }) if resolved_ids.length < ids.length
      resolved_ids.uniq!
      raise ArgumentError, '선택할 오류 Entity를 찾을 수 없습니다.' if resolved_ids.length != ids.length

      selected.concat(resolved_ids)
      selected.select { |entity| valid_entity?(entity) }.uniq
    end

    def apply_camera(model, settings, frame_paths)
      view = settings.fetch(:view, :keep).to_s
      zoom = settings.fetch(:zoom, :none).to_s
      if view == 'top' && zoom == 'frame'
        frame_path = frame_paths.first
        frame_top_view(model, frame_path.last, frame_path)
        return
      end

      fit_focused_view(model) if zoom == 'extents'
      needs_action = %w[iso top front right].include?(view) || settings[:projection].to_s == 'parallel'
      sender = @action_sender || (Sketchup if defined?(Sketchup)) if needs_action
      raise 'SketchUp View Action을 실행할 수 없습니다.' if needs_action && !sender
      sender.send_action('viewIso:') if view == 'iso'
      sender.send_action('viewTop:') if view == 'top'
      sender.send_action('viewFront:') if view == 'front'
      sender.send_action('viewRight:') if view == 'right'
      force_parallel_projection(model, sender) if settings[:projection].to_s == 'parallel'
      model.active_view.invalidate if model.respond_to?(:active_view) && model.active_view.respond_to?(:invalidate)
    end

    def force_parallel_projection(model, sender)
      return unless model.respond_to?(:active_view)

      camera = model.active_view.camera if model.active_view.respond_to?(:camera)
      sender.send_action(10_519) if camera&.respond_to?(:perspective?) && camera.perspective?
    end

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

    def isolate_paths(model, entity_paths, xray: true)
      model.active_path = duplicate_path(@original_active_path)
      model.rendering_options[HIDE_REST_OF_MODEL_KEY] = false
      set_focus_rendering_options(model, DRAW_HIDDEN_OBJECT_KEYS, false)
      set_focus_rendering_option(model, XRAY_KEY, true) if xray

      keep_children = Hash.new { |hash, parent| hash[parent] = [] }
      entity_paths.each do |path|
        path.each_cons(2) { |parent, child| keep_children[parent] << child }
      end

      root_entities = model.entities if model.respond_to?(:entities)
      hide_container_branches(root_entities, entity_paths.map(&:first))
      keep_children.each do |parent, children|
        hide_container_branches(contained_entities(parent), children)
      end
      entity_paths.flatten.uniq.each { |entity| show_entity(entity) }
      model.selection.clear if model.respond_to?(:selection)
    end

    def active_entities_by_id(model, entity_ids)
      ids = Array(entity_ids).map(&:to_s).reject(&:empty?).uniq
      return [] if ids.empty?

      entities = model.active_entities if model.respond_to?(:active_entities)
      Array(entities&.to_a).select do |entity|
        entity.respond_to?(:persistent_id) && ids.include?(entity.persistent_id.to_s)
      end
    end

    def hide_container_branches(entities, kept_entities)
      kept = Array(kept_entities)
      Array(entities&.to_a).each do |entity|
        next if kept.include?(entity) || !group_or_component_instance?(entity)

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

    def show_instance_subtree(entity, visited = {})
      return unless group_or_component_instance?(entity)
      return if visited[entity.object_id]

      visited[entity.object_id] = true
      show_entity(entity)
      Array(contained_entities(entity)&.to_a).each do |child|
        show_instance_subtree(child, visited) if group_or_component_instance?(child)
      end
    end

    def set_hidden(entity, hidden)
      return unless entity.respond_to?(:hidden?) && entity.respond_to?(:hidden=)
      return unless valid_entity?(entity)

      unless @pair_hidden_states.any? { |candidate, _value| candidate.equal?(entity) }
        @pair_hidden_states << [entity, entity.hidden?]
      end
      entity.hidden = hidden
    end

    def set_focus_rendering_options(model, keys, value)
      Array(keys).each { |key| set_focus_rendering_option(model, key, value) }
    end

    def set_focus_rendering_option(model, key, value)
      options = model.rendering_options
      return unless options.respond_to?(:keys) && options.keys.include?(key)

      @pair_rendering_states[key] = options[key] unless @pair_rendering_states.key?(key)
      options[key] = value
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

    def fit_focused_view(model)
      return unless model.respond_to?(:active_view)

      view = model.active_view
      return unless view&.respond_to?(:zoom_extents)

      view.zoom_extents
      view.invalidate if view.respond_to?(:invalidate)
    rescue StandardError
      nil
    end

    def frame_top_view(model, entity, instance_path)
      return unless model.respond_to?(:active_view)

      view = model.active_view
      points = entity_world_bounds_points(entity, instance_path)
      spec = top_camera_spec(points, aspect: viewport_aspect(view))
      camera = Sketchup::Camera.new(
        Geom::Point3d.new(*spec[:eye]),
        Geom::Point3d.new(*spec[:target]),
        Geom::Vector3d.new(*spec[:up]),
        false
      )
      camera.height = spec[:height]
      view.camera = camera
      view.invalidate if view.respond_to?(:invalidate)
    end

    def entity_world_bounds_points(entity, instance_path)
      definition = entity.definition if entity.respond_to?(:definition)
      bounds = definition.bounds if definition&.respond_to?(:bounds)
      raise ArgumentError, 'Door Bounds를 확인할 수 없습니다.' unless bounds&.respond_to?(:corner)
      raise ArgumentError, 'Door 변환 정보를 확인할 수 없습니다.' unless instance_path.respond_to?(:transformation)

      transformation = instance_path.transformation
      8.times.map do |index|
        point = bounds.corner(index).transform(transformation)
        coordinates(point)
      end
    end

    def top_camera_spec(points, aspect:)
      raise ArgumentError, 'Door Bounds 좌표가 부족합니다.' if points.length < 2

      x_min, x_max = points.map { |point| point[0] }.minmax
      y_min, y_max = points.map { |point| point[1] }.minmax
      z_min, z_max = points.map { |point| point[2] }.minmax
      target = [
        (x_min + x_max) * 0.5,
        (y_min + y_max) * 0.5,
        (z_min + z_max) * 0.5
      ]
      safe_aspect = aspect.to_f.positive? ? aspect.to_f : 1.0
      height = [
        y_max - y_min,
        (x_max - x_min) / safe_aspect,
        MIN_CAMERA_DISTANCE
      ].max * CAMERA_FRAME_MARGIN
      depth = z_max - z_min
      distance = [height * 2.0, depth * 2.0, MIN_CAMERA_DISTANCE].max

      {
        eye: [target[0], target[1], target[2] + distance],
        target: target,
        up: [0.0, 1.0, 0.0],
        height: height
      }
    end

    def viewport_aspect(view)
      width = view.respond_to?(:vpwidth) ? view.vpwidth.to_f : 0.0
      height = view.respond_to?(:vpheight) ? view.vpheight.to_f : 0.0
      return 1.0 unless width.positive? && height.positive?

      width / height
    end

    def coordinates(value)
      [value.x.to_f, value.y.to_f, value.z.to_f]
    end

    def find_entity(model, entity_id)
      persistent_id = Integer(entity_id)
      if model.respond_to?(:find_entity_by_persistent_id)
        return model.find_entity_by_persistent_id(persistent_id)
      end

      entities = model.active_entities if model.respond_to?(:active_entities)
      Array(entities&.to_a).find do |entity|
        entity.respond_to?(:persistent_id) && entity.persistent_id == persistent_id
      end
    rescue ArgumentError, TypeError
      nil
    end

    def group_or_component_instance?(entity)
      return false unless valid_entity?(entity) && entity.respond_to?(:typename)

      %w[Group ComponentInstance].include?(entity.typename.to_s)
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
