# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  class ModelFocusService
    HIDE_REST_OF_MODEL_KEY = 'InactiveHidden'.freeze
    DRAW_HIDDEN_OBJECT_KEYS = %w[ROPDrawHiddenObjects DrawHiddenObjects].freeze
    DRAW_HIDDEN_GEOMETRY_KEYS = %w[ROPDrawHiddenGeometry DrawHiddenGeometry].freeze
    XRAY_KEY = 'ModelTransparency'.freeze
    CAMERA_FRAME_MARGIN = 1.25
    VECTOR_EPSILON = 1.0e-9
    MIN_CAMERA_DISTANCE = 1.0e-4

    def initialize(action_sender: nil)
      @action_sender = action_sender
    end

    def focus(model, persistent_id_path, focus_mode = nil, focus_entity_ids = nil)
      return error('Focus할 Group 경로가 없습니다.') if persistent_id_path.to_s.empty?

      remember_state(model)
      reset_current_focus(model)
      instance_path = model.instance_path_from_pid_path(persistent_id_path.to_s)
      unless instance_path
        restore
        return error('Focus할 Group을 찾을 수 없습니다.')
      end

      if focus_mode.to_s == 'instance_selection'
        entities = instance_path.to_a
        target = entities.last
        unless component_instance?(target)
          restore
          return error('선택할 Component Instance를 찾을 수 없습니다.')
        end

        parent_path = entities[0...-1]
        model.active_path = parent_path.empty? ? nil : parent_path
        model.selection.clear
        model.selection.add([target])
        return { ok: true }
      end

      model.active_path = instance_path
      case focus_mode.to_s
      when 'rm_floor'
        entities = instance_path.to_a
        if entities.length < 2
          restore
          return error('Door가 속한 층 Group을 찾을 수 없습니다.')
        end

        isolate_paths(model, [entities.first(2)], xray: false)
        show_subtree(entities[1])
        select_path_target(model, entities)
        frame_top_view(model, entities.last, instance_path)
      when 'solid_group'
        model.rendering_options[HIDE_REST_OF_MODEL_KEY] = true
        set_focus_rendering_options(model, DRAW_HIDDEN_OBJECT_KEYS, false)
        fit_focused_view(model)
      when 'group_face_selection'
        model.rendering_options[HIDE_REST_OF_MODEL_KEY] = true
        set_focus_rendering_options(model, DRAW_HIDDEN_OBJECT_KEYS, false)
        set_focus_rendering_options(model, DRAW_HIDDEN_GEOMETRY_KEYS, false)
        targets = active_entities_by_id(model, focus_entity_ids)
        faces = targets.select { |entity| face?(entity) }
        expected_count = Array(focus_entity_ids).map(&:to_s).reject(&:empty?).uniq.length
        if faces.length != expected_count
          restore
          return error('Focus할 Group 내부의 뒤집힌 Face를 찾을 수 없습니다.')
        end

        model.selection.clear
        model.selection.add(faces)
        fit_isometric_view(model)
      when 'group_entities'
        model.rendering_options[HIDE_REST_OF_MODEL_KEY] = true
        set_focus_rendering_options(model, DRAW_HIDDEN_OBJECT_KEYS, false)
        set_focus_rendering_options(model, DRAW_HIDDEN_GEOMETRY_KEYS, false)
        targets = active_entities_by_id(model, focus_entity_ids)
        if targets.empty?
          restore
          return error('Focus할 Group 내부 오류 Entity를 찾을 수 없습니다.')
        end

        isolate_active_entities(model, targets)
        fit_focused_view(model)
      end

      { ok: true }
    rescue StandardError => e
      restore
      error("Group Focus 중 오류가 발생했습니다: #{e.message}")
    end

    def focus_face(model, persistent_id_path, entity_id)
      return error('Focus할 Group 경로가 없습니다.') if persistent_id_path.to_s.empty?
      return error('Focus할 Face ID가 없습니다.') if entity_id.to_s.empty?

      remember_state(model)
      reset_current_focus(model)
      instance_path = model.instance_path_from_pid_path(persistent_id_path.to_s)
      unless instance_path
        restore
        return error('Focus할 Group을 찾을 수 없습니다.')
      end

      model.active_path = instance_path
      model.rendering_options[HIDE_REST_OF_MODEL_KEY] = true
      face = find_entity(model, entity_id)
      unless face?(face)
        restore
        return error('Focus할 Face를 찾을 수 없습니다.')
      end

      model.selection.clear
      model.selection.add([face])
      frame_face(model, face, instance_path)

      { ok: true }
    rescue StandardError => e
      restore
      error("Face Focus 중 오류가 발생했습니다: #{e.message}")
    end

    def focus_pair(model, persistent_id_paths)
      paths = Array(persistent_id_paths).map(&:to_s).reject(&:empty?).uniq
      return error('Focus할 Solid Entity 경로가 부족합니다.') if paths.length < 2

      remember_state(model)
      reset_current_focus(model)
      instance_paths = paths.map { |path| model.instance_path_from_pid_path(path) }
      if instance_paths.any?(&:nil?)
        restore
        return error('Focus할 Solid Entity를 찾을 수 없습니다.')
      end

      entity_paths = instance_paths.map(&:to_a)
      if entity_paths.any?(&:empty?)
        restore
        return error('Focus할 Solid Entity 경로가 올바르지 않습니다.')
      end

      isolate_paths(model, entity_paths)
      fit_isometric_view(model)

      { ok: true }
    rescue StandardError => e
      restore
      error("Solid Entity Focus 중 오류가 발생했습니다: #{e.message}")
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

    def isolate_paths(model, entity_paths, xray: true)
      model.active_path = duplicate_path(@original_active_path)
      model.rendering_options[HIDE_REST_OF_MODEL_KEY] = false
      set_focus_rendering_options(model, DRAW_HIDDEN_OBJECT_KEYS, false)
      set_focus_rendering_option(model, XRAY_KEY, true) if xray

      keep_children = Hash.new { |hash, parent| hash[parent] = [] }
      entity_paths.each do |path|
        path.each_cons(2) { |parent, child| keep_children[parent] << child }
      end

      hide_except(model.entities, entity_paths.map(&:first))
      keep_children.each do |parent, children|
        hide_except(contained_entities(parent), children)
      end
      entity_paths.flatten.uniq.each { |entity| show_entity(entity) }
      model.selection.clear if model.respond_to?(:selection)
    end

    def isolate_active_entities(model, targets)
      entities = model.active_entities if model.respond_to?(:active_entities)
      hide_except(entities, targets)
      Array(targets).each { |entity| show_entity(entity) }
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

    def show_subtree(entity, visited = {})
      return unless entity
      return if visited[entity.object_id]

      visited[entity.object_id] = true
      show_entity(entity)
      Array(contained_entities(entity)&.to_a).each do |child|
        show_entity(child)
        show_subtree(child, visited) if contained_entities(child)
      end
    end

    def select_path_target(model, entities)
      parent_path = entities[0...-1]
      model.active_path = parent_path.empty? ? nil : parent_path
      return unless model.respond_to?(:selection)

      model.selection.clear
      model.selection.add([entities.last])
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

    def fit_isometric_view(model)
      return unless model.respond_to?(:active_view)

      fit_focused_view(model)
      view = model.active_view
      return unless view

      sender = @action_sender || Sketchup
      sender.send_action('viewIso:')
      camera = view.camera if view.respond_to?(:camera)
      sender.send_action(10_519) if camera&.respond_to?(:perspective?) && camera.perspective?
      view.invalidate if view.respond_to?(:invalidate)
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

    def frame_face(model, face, instance_path)
      view = model.active_view
      current_camera = view.camera
      world_points, world_normal = face_world_geometry(face, instance_path)
      spec = face_camera_spec(
        world_points,
        world_normal,
        perspective: current_camera.perspective?,
        fov: current_camera.fov,
        fov_is_height: current_camera.respond_to?(:fov_is_height?) && current_camera.fov_is_height?,
        aspect: viewport_aspect(view)
      )

      camera = Sketchup::Camera.new(
        Geom::Point3d.new(*spec[:eye]),
        Geom::Point3d.new(*spec[:target]),
        Geom::Vector3d.new(*spec[:up]),
        spec[:perspective],
        spec[:fov]
      )
      if spec[:perspective]
        camera.aspect_ratio = 0.0 if camera.respond_to?(:aspect_ratio=)
      else
        camera.height = spec[:height]
      end

      view.camera = camera
      view.invalidate if view.respond_to?(:invalidate)
    end

    def face_world_geometry(face, instance_path)
      local_points = face.outer_loop.vertices.map(&:position)
      raise ArgumentError, 'Face 꼭짓점이 부족합니다.' if local_points.length < 3

      origin = local_points.first
      second_index = (1...local_points.length).find do |index|
        (local_points[index] - origin).length > VECTOR_EPSILON
      end
      third_index = (1...local_points.length).find do |index|
        next false if index == second_index

        first_edge = local_points[second_index] - origin
        second_edge = local_points[index] - origin
        first_edge.cross(second_edge).length > VECTOR_EPSILON
      end
      raise ArgumentError, 'Face 평면을 계산할 수 없습니다.' unless second_index && third_index

      transformation = instance_path.transformation
      transformed = local_points.map { |point| point.transform(transformation) }
      world_normal = (transformed[second_index] - transformed.first).cross(
        transformed[third_index] - transformed.first
      )
      transformed_face_normal = face.normal.transform(transformation)
      world_normal.reverse! if coordinate_dot(coordinates(world_normal), coordinates(transformed_face_normal)).negative?

      [
        transformed.map { |point| coordinates(point) },
        normalize_coordinates(coordinates(world_normal))
      ]
    end

    def face_camera_spec(points, normal, perspective:, fov:, fov_is_height:, aspect:)
      raise ArgumentError, 'Face 좌표가 부족합니다.' if points.length < 3

      normal = normalize_coordinates(normal)
      up = reject_axis([0.0, 0.0, 1.0], normal)
      up = reject_axis([0.0, 1.0, 0.0], normal) if coordinate_length(up) < VECTOR_EPSILON
      up = reject_axis([1.0, 0.0, 0.0], normal) if coordinate_length(up) < VECTOR_EPSILON
      up = normalize_coordinates(up)

      direction = coordinate_scale(normal, -1.0)
      right = normalize_coordinates(coordinate_cross(direction, up))
      up = normalize_coordinates(coordinate_cross(right, direction))
      if up[2] < -VECTOR_EPSILON
        up = coordinate_scale(up, -1.0)
        right = normalize_coordinates(coordinate_cross(direction, up))
      end
      up[2] = 0.0 if up[2].abs < VECTOR_EPSILON

      origin = points.first
      offsets = points.map { |point| coordinate_subtract(point, origin) }
      horizontal = offsets.map { |offset| coordinate_dot(offset, right) }
      vertical = offsets.map { |offset| coordinate_dot(offset, up) }
      horizontal_min, horizontal_max = horizontal.minmax
      vertical_min, vertical_max = vertical.minmax
      horizontal_mid = (horizontal_min + horizontal_max) * 0.5
      vertical_mid = (vertical_min + vertical_max) * 0.5
      target = coordinate_add(
        origin,
        coordinate_add(
          coordinate_scale(right, horizontal_mid),
          coordinate_scale(up, vertical_mid)
        )
      )

      half_width = [(horizontal_max - horizontal_min) * 0.5, VECTOR_EPSILON].max
      half_height = [(vertical_max - vertical_min) * 0.5, VECTOR_EPSILON].max
      safe_aspect = aspect.to_f.positive? ? aspect.to_f : 1.0
      safe_fov = [[fov.to_f, 1.0].max, 120.0].min

      if perspective
        measured_half_angle = safe_fov * Math::PI / 360.0
        if fov_is_height
          vertical_half_angle = measured_half_angle
          horizontal_half_angle = Math.atan(Math.tan(vertical_half_angle) * safe_aspect)
        else
          horizontal_half_angle = measured_half_angle
          vertical_half_angle = Math.atan(Math.tan(horizontal_half_angle) / safe_aspect)
        end
        distance = [
          half_width / Math.tan(horizontal_half_angle),
          half_height / Math.tan(vertical_half_angle),
          MIN_CAMERA_DISTANCE
        ].max * CAMERA_FRAME_MARGIN
        height = nil
      else
        height = [
          half_height * 2.0,
          half_width * 2.0 / safe_aspect,
          MIN_CAMERA_DISTANCE
        ].max * CAMERA_FRAME_MARGIN
        diagonal = Math.sqrt((half_width * 2.0)**2 + (half_height * 2.0)**2)
        distance = [diagonal * 2.0, height * 2.0, MIN_CAMERA_DISTANCE].max
      end

      {
        eye: coordinate_add(target, coordinate_scale(normal, distance)),
        target: target,
        up: up,
        perspective: perspective,
        fov: safe_fov,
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

    def reject_axis(vector, axis)
      coordinate_subtract(vector, coordinate_scale(axis, coordinate_dot(vector, axis)))
    end

    def normalize_coordinates(vector)
      length = coordinate_length(vector)
      raise ArgumentError, '길이가 0인 벡터입니다.' if length < VECTOR_EPSILON

      coordinate_scale(vector, 1.0 / length)
    end

    def coordinate_length(vector)
      Math.sqrt(coordinate_dot(vector, vector))
    end

    def coordinate_dot(first, second)
      first[0] * second[0] + first[1] * second[1] + first[2] * second[2]
    end

    def coordinate_cross(first, second)
      [
        first[1] * second[2] - first[2] * second[1],
        first[2] * second[0] - first[0] * second[2],
        first[0] * second[1] - first[1] * second[0]
      ]
    end

    def coordinate_add(first, second)
      [first[0] + second[0], first[1] + second[1], first[2] + second[2]]
    end

    def coordinate_subtract(first, second)
      [first[0] - second[0], first[1] - second[1], first[2] - second[2]]
    end

    def coordinate_scale(vector, scale)
      [vector[0] * scale, vector[1] * scale, vector[2] * scale]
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

    def face?(entity)
      valid_entity?(entity) && entity.respond_to?(:typename) && entity.typename.to_s == 'Face'
    end

    def component_instance?(entity)
      valid_entity?(entity) && entity.respond_to?(:typename) &&
        entity.typename.to_s == 'ComponentInstance'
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
