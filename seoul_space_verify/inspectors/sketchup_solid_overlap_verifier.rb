# frozen_string_literal: true
# encoding: UTF-8

module SeoulSpaceVerify
  # Confirms Native overlap candidates with SketchUp's own solid Boolean
  # intersection on disposable connected-shell copies.
  class SketchupSolidOverlapVerifier
    LINEAR_TOLERANCE_INCHES = 1.0e-7
    VOLUME_TOLERANCE_IN3 = 1.0e-9
    ATTRIBUTE_DICTIONARY = 'SeoulSpaceVerify.SolidOverlap'.freeze

    def self.connected_face_components(faces)
      remaining = Array(faces).each_with_object({}) { |face, memo| memo[face] = true }
      components = []
      until remaining.empty?
        seed = remaining.keys.first
        remaining.delete(seed)
        stack = [seed]
        component = []
        until stack.empty?
          face = stack.pop
          component << face
          next unless face.respond_to?(:edges)

          face.edges.each do |edge|
            next unless edge.respond_to?(:faces)

            edge.faces.each do |neighbor|
              next unless remaining.delete(neighbor)

              stack << neighbor
            end
          end
        end
        components << component
      end
      components
    end

    def initialize(model_provider = nil)
      @model_provider = model_provider || -> { Sketchup.active_model }
    end

    def begin_session(contexts, target_entities)
      end_session
      model = @model_provider.call
      raise 'SketchUp 모델을 찾을 수 없습니다.' unless model
      raise '임시 Solid를 생성할 Entities를 찾을 수 없습니다.' unless target_entities&.respond_to?(:add_group)

      started = model.start_operation('Check Modeling Solid Overlap', true)
      raise '임시 Solid 검사 작업을 시작할 수 없습니다.' unless started

      @session = {
        model: model,
        operation_started: true,
        temporary_entities: [],
        shells_by_context: {},
        allowed_context_ids: Array(contexts).to_h { |context| [context.object_id, true] },
        target_entities: target_entities
      }
      workspace = target_entities.add_group
      @session[:temporary_entities] << workspace if workspace
      workspace_entities = workspace.entities if workspace&.respond_to?(:entities)
      raise 'Solid 검사 작업 공간을 만들 수 없습니다.' unless workspace_entities

      workspace.name = 'SeoulSpaceVerify Solid Overlap Workspace' if workspace.respond_to?(:name=)
      workspace.hidden = true if workspace.respond_to?(:hidden=)
      workspace.set_attribute(ATTRIBUTE_DICTIONARY, 'temporary', true) if workspace.respond_to?(:set_attribute)
      @session[:workspace] = workspace
      @session[:workspace_entities] = workspace_entities

      true
    rescue StandardError
      end_session
      raise
    end

    def end_session
      session = @session
      @session = nil
      return false unless session

      begin
        session[:model].abort_operation if session[:operation_started]
      rescue StandardError
        nil
      ensure
        erase_temporary_entities(session[:temporary_entities])
        erase_tagged_workspaces(session[:target_entities])
      end
      true
    end

    def candidate_pairs(contexts)
      solids = Array(contexts).select { |context| context[:leaf] && context[:solid] }
      bounded = solids.filter_map do |context|
        bounds = transformed_bounds(context)
        [context, bounds] if bounds
      end

      active = []
      pairs = []
      bounded.sort_by { |_context, bounds| bounds[:min][0] }.each do |current|
        current_min_x = current[1][:min][0]
        active.reject! do |_context, bounds|
          bounds[:max][0] - current_min_x <= LINEAR_TOLERANCE_INCHES
        end
        active.each do |candidate|
          if bounds_overlap_with_volume?(candidate[1], current[1])
            pairs << [candidate[0], current[0]]
          end
        end
        active << current
      end
      pairs
    rescue StandardError
      []
    end

    def candidate_cross_pairs(first_contexts, second_contexts)
      first = bounded_contexts(first_contexts)
      second = bounded_contexts(second_contexts)
      events = first.map { |item| [item[1][:min][0], :first, item] } +
               second.map { |item| [item[1][:min][0], :second, item] }
      active = { first: [], second: [] }
      pairs = []

      events.sort_by(&:first).each do |minimum_x, side, current|
        active.each_value do |items|
          items.reject! { |_context, bounds| bounds[:max][0] - minimum_x <= LINEAR_TOLERANCE_INCHES }
        end
        other_side = side == :first ? :second : :first
        active[other_side].each do |candidate|
          next unless bounds_overlap_with_volume?(candidate[1], current[1])

          pairs << (side == :first ? [current[0], candidate[0]] : [candidate[0], current[0]])
        end
        active[side] << current
      end
      pairs
    rescue StandardError
      []
    end

    def release_contexts(contexts)
      return false unless @session

      Array(contexts).compact.uniq.each do |context|
        shells = @session[:shells_by_context].delete(context.object_id)
        Array(shells).each do |shell|
          group = shell[:group]
          @session[:temporary_entities].delete(group)
          erase_temporary_entities([group])
        end
      end
      true
    end

    def inspect_pair(
      first,
      second,
      target_entities,
      overlay_parent_transformation = nil,
      overlap_tolerance_inches: LINEAR_TOLERANCE_INCHES
    )
      overlap_tolerance = valid_overlap_tolerance(overlap_tolerance_inches)
      if prepared_session_for?(target_entities)
        return inspect_prepared_pair(
          first,
          second,
          overlay_parent_transformation,
          overlap_tolerance
        )
      end

      model = @model_provider.call
      return failure('SketchUp 모델을 찾을 수 없습니다.') unless model
      return failure('임시 Solid를 생성할 Entities를 찾을 수 없습니다.') unless target_entities

      operation_started = false
      temporary_entities = []
      shell_pairs = nil
      if target_entities.respond_to?(:add_group)
        first_shells = shell_descriptors(first)
        second_shells = shell_descriptors(second)
        if first_shells.empty? || second_shells.empty?
          return failure('Solid를 연결된 Shell로 분리할 수 없습니다.')
        end

        shell_pairs = shell_candidate_pairs(first_shells, second_shells)
        return overlap_result(0.0, nil) if shell_pairs.empty?
      end

      started = model.start_operation('Check Modeling Solid Overlap', true)
      return failure('임시 Solid 검사 작업을 시작할 수 없습니다.') unless started

      operation_started = true

      if shell_pairs
        inspect_pair_by_shells(
          shell_pairs,
          target_entities,
          overlay_parent_transformation,
          overlap_tolerance
        )
      else
        inspect_pair_as_groups(
          first,
          second,
          target_entities,
          overlay_parent_transformation,
          temporary_entities,
          overlap_tolerance
        )
      end
    rescue StandardError => e
      failure("#{e.class}: #{e.message}")
    ensure
      if operation_started
        begin
          model.abort_operation
        rescue StandardError
          nil
        ensure
          erase_temporary_entities(temporary_entities)
        end
      end
    end

    private

    def prepared_session_for?(target_entities)
      @session && @session[:target_entities].equal?(target_entities)
    end

    def inspect_prepared_pair(first, second, overlay_parent_transformation, overlap_tolerance)
      first_shells = prepared_shells(first)
      second_shells = prepared_shells(second)
      return failure('Solid를 연결된 Shell로 분리할 수 없습니다.') if first_shells.empty? || second_shells.empty?

      shell_pairs = shell_candidate_pairs(first_shells, second_shells)
      return overlap_result(0.0, nil) if shell_pairs.empty?

      parent_transformation = compose_transformation(
        overlay_parent_transformation,
        entity_transformation(@session[:workspace])
      )
      inspect_shell_pairs(shell_pairs, parent_transformation, overlap_tolerance) do |shell, temporary_entities|
        duplicate_shell_operand(shell, @session[:workspace_entities], temporary_entities)
      end
    rescue StandardError => e
      failure("#{e.class}: #{e.message}")
    end

    def prepared_shells(context)
      cached = @session[:shells_by_context][context.object_id]
      return cached if cached
      unless @session[:allowed_context_ids][context.object_id]
        raise 'Solid 검사 세션에서 원본 Solid를 찾을 수 없습니다.'
      end

      descriptors = shell_descriptors(context)
      raise 'Solid를 연결된 Shell로 분리할 수 없습니다.' if descriptors.empty?

      @session[:shells_by_context][context.object_id] = descriptors.each_with_index.map do |descriptor, index|
        shell_group = build_shell_operand(
          descriptor,
          @session[:workspace_entities],
          @session[:temporary_entities]
        )
        raise 'Solid Shell 검사 복사본을 만들 수 없습니다.' unless shell_group

        tag_shell(shell_group, context, index)
        descriptor.merge(group: shell_group)
      end
    end

    def inspect_pair_by_shells(
      shell_pairs,
      target_entities,
      overlay_parent_transformation,
      overlap_tolerance
    )
      # SketchUp can misclassify disconnected volumes when a whole multi-shell
      # group is passed to Group#intersect, so rebuild only each candidate
      # shell in a new empty group. Never explode or regroup source entities.
      inspect_shell_pairs(shell_pairs, overlay_parent_transformation, overlap_tolerance) do |shell, pair_entities|
        build_shell_operand(shell, target_entities, pair_entities)
      end
    end

    def inspect_shell_pairs(shell_pairs, overlay_parent_transformation, overlap_tolerance)
      volume = 0.0
      geometries = []
      shell_pairs.each do |first_shell, second_shell|
        pair_entities = []
        first_operand = yield(first_shell, pair_entities)
        second_operand = yield(second_shell, pair_entities)
        unless first_operand && second_operand
          return failure('Solid Shell 검사 복사본을 만들 수 없습니다.')
        end
        unless first_operand.respond_to?(:intersect)
          return failure('Solid Boolean 교차 기능을 사용할 수 없습니다.')
        end

        result = first_operand.intersect(second_operand)
        pair_entities << result if result
        intersection_component_results(result, overlay_parent_transformation).each do |component|
          next unless qualifying_intersection_component?(component, overlap_tolerance)

          volume += component[:volume]
          geometries << component[:geometry] if component[:geometry]
        end
      ensure
        erase_temporary_entities(pair_entities)
      end

      overlap_result(volume, merge_overlay_geometries(geometries))
    end

    def inspect_pair_as_groups(
      first,
      second,
      target_entities,
      overlay_parent_transformation,
      temporary_entities,
      overlap_tolerance
    )
      first_copy = build_boolean_copy(first, target_entities)
      second_copy = build_boolean_copy(second, target_entities)
      temporary_entities.concat([first_copy, second_copy].compact)
      return failure('Solid 검사 복사본을 만들 수 없습니다.') unless first_copy && second_copy
      return failure('Solid Boolean 교차 기능을 사용할 수 없습니다.') unless first_copy.respond_to?(:intersect)

      result = first_copy.intersect(second_copy)
      temporary_entities << result if result
      components = intersection_component_results(result, overlay_parent_transformation).select do |component|
        qualifying_intersection_component?(component, overlap_tolerance)
      end
      volume = components.sum { |component| component[:volume] }
      overlap_result(volume, merge_overlay_geometries(components.map { |component| component[:geometry] }))
    end

    def overlap_result(volume, geometry)
      {
        ok: true,
        overlap: volume > VOLUME_TOLERANCE_IN3,
        volume_in3: volume,
        volume_mm3: volume * (25.4**3),
        overlay_geometry: geometry
      }
    end

    def shell_descriptors(context)
      faces = source_entities(context).select { |entity| entity.typename.to_s == 'Face' }
      transformation = context[:transformation]
      connected_face_components(faces).filter_map do |component_faces|
        point_cache = {}
        face_copies = component_faces.map do |face|
          face_copy_descriptor(face, transformation, point_cache)
        end
        points = point_cache.values
        next if face_copies.empty? || points.empty?

        {
          faces: face_copies,
          bounds: point_bounds(points)
        }
      end
    rescue StandardError
      []
    end

    def source_entities(context)
      group = context[:group]
      definition = group.definition if group&.respond_to?(:definition)
      definition_entities = definition.entities if definition&.respond_to?(:entities)
      definition_entities ? definition_entities.to_a : []
    end

    def face_copy_descriptor(face, transformation, point_cache)
      outer_loop = face.outer_loop
      loops = Array(face.loops)
      holes = loops.reject do |loop|
        loop.equal?(outer_loop) || (loop.respond_to?(:outer?) && loop.outer?)
      end
      {
        outer_loop: transformed_loop_points(outer_loop, transformation, point_cache),
        holes: holes.map do |loop|
          transformed_loop_points(loop, transformation, point_cache)
        end
      }
    end

    def transformed_loop_points(loop, transformation, point_cache)
      points = Array(loop.vertices).map do |vertex|
        point_cache[vertex.object_id] ||= transform_point(vertex.position, transformation)
      end
      raise ArgumentError, 'Face Loop의 꼭짓점이 3개보다 적습니다.' if points.length < 3

      points
    end

    def connected_face_components(faces)
      self.class.connected_face_components(faces)
    end

    def shell_candidate_pairs(first_shells, second_shells)
      first_shells.product(second_shells).filter_map do |first, second|
        [first, second] if bounds_overlap_with_volume?(first[:bounds], second[:bounds])
      end
    end

    def bounded_contexts(contexts)
      Array(contexts).select { |context| context[:leaf] && context[:solid] }.filter_map do |context|
        bounds = transformed_bounds(context)
        [context, bounds] if bounds
      end
    end

    def build_shell_operand(shell, target_entities, temporary_entities)
      group = target_entities.add_group
      temporary_entities << group if group
      entities = group.entities if group&.respond_to?(:entities)
      return nil unless entities&.respond_to?(:build)

      face_count = 0
      entities.build do |builder|
        shell[:faces].each do |face_copy|
          outer_loop = face_copy[:outer_loop]
          holes = face_copy[:holes]
          face = if holes.empty?
                   builder.add_face(outer_loop)
                 else
                   builder.add_face(outer_loop, holes: holes)
                 end
          face_count += 1 if face
        end
      end
      return nil unless face_count == shell[:faces].length
      return nil unless manifold?(group)

      group
    rescue StandardError
      nil
    end

    def duplicate_shell_operand(shell, target_entities, temporary_entities)
      source = shell[:group]
      return nil unless source&.respond_to?(:definition)
      return nil unless target_entities.respond_to?(:add_instance)

      copy = target_entities.add_instance(source.definition, entity_transformation(source))
      temporary_entities << copy if copy
      copy.make_unique if copy&.respond_to?(:make_unique)
      copy
    rescue StandardError
      nil
    end

    def tag_shell(shell, context, shell_index)
      return unless shell.respond_to?(:set_attribute)

      group = context[:group]
      source_id = if group&.respond_to?(:persistent_id)
                    group.persistent_id
                  elsif group&.respond_to?(:entityID)
                    group.entityID
                  else
                    group.object_id
                  end
      persistent_path = Array(context[:instance_path]).filter_map do |entity|
        entity.persistent_id if entity.respond_to?(:persistent_id)
      end
      shell.set_attribute(ATTRIBUTE_DICTIONARY, 'source_id', source_id)
      shell.set_attribute(ATTRIBUTE_DICTIONARY, 'source_path', Array(context[:path]).join(' > '))
      shell.set_attribute(ATTRIBUTE_DICTIONARY, 'source_pid_path', persistent_path.join('.'))
      shell.set_attribute(ATTRIBUTE_DICTIONARY, 'shell_index', shell_index)
    end

    def transformed_bounds(context)
      group = context[:group]
      return nil unless group.respond_to?(:definition)

      definition = group.definition
      return nil unless definition&.respond_to?(:bounds)

      bounds = definition.bounds
      return nil unless bounds&.respond_to?(:corner)

      points = 8.times.map do |index|
        transform_point(bounds.corner(index), context[:transformation])
      end
      coordinates = points.map { |point| [point.x.to_f, point.y.to_f, point.z.to_f] }
      {
        min: 3.times.map { |axis| coordinates.map { |row| row[axis] }.min },
        max: 3.times.map { |axis| coordinates.map { |row| row[axis] }.max }
      }
    end

    def transform_point(point, transformation)
      return point unless transformation
      return point.transform(transformation) if point.respond_to?(:transform)

      transformation * point
    end

    def bounds_overlap_with_volume?(first, second)
      3.times.all? do |axis|
        overlap = [first[:max][axis], second[:max][axis]].min -
                  [first[:min][axis], second[:min][axis]].max
        overlap > LINEAR_TOLERANCE_INCHES
      end
    end

    def build_boolean_copy(context, target_entities)
      group = context[:group]
      return nil unless group.respond_to?(:definition)
      return nil unless target_entities.respond_to?(:add_instance)

      copy = target_entities.add_instance(group.definition, context[:transformation])
      copy.make_unique if copy&.respond_to?(:make_unique)
      copy
    end

    def solid_volume(entity)
      return 0.0 unless entity&.respond_to?(:volume)
      return 0.0 unless manifold?(entity)

      volume = entity.volume.to_f
      volume.positive? ? volume : 0.0
    rescue StandardError
      0.0
    end

    def intersection_component_results(entity, parent_transformation)
      return [] unless manifold?(entity)

      definition = entity.definition if entity.respond_to?(:definition)
      entities = definition.entities if definition&.respond_to?(:entities)
      faces = entities&.to_a&.select { |child| child.typename.to_s == 'Face' }
      return fallback_intersection_result(entity, parent_transformation) if faces.nil? || faces.empty?

      components = connected_face_components(faces)
      unless components.all? { |component| closed_face_component?(component) }
        return fallback_intersection_result(entity, parent_transformation)
      end

      transformation = entity_transformation(entity)
      components.map do |component|
        geometry = overlay_geometry(entity, parent_transformation, component)
        {
          volume: face_component_volume(component, transformation),
          geometry: geometry,
          bounds: geometry && geometry[:bounds],
          tolerance_applicable: true
        }
      end
    end

    def fallback_intersection_result(entity, parent_transformation)
      volume = solid_volume(entity)
      return [] unless volume.positive?

      geometry = overlay_geometry(entity, parent_transformation)
      [{
        volume: volume,
        geometry: geometry,
        bounds: geometry && geometry[:bounds],
        tolerance_applicable: false
      }]
    end

    def qualifying_intersection_component?(component, overlap_tolerance)
      return false unless component[:volume].to_f > VOLUME_TOLERANCE_IN3
      return true unless component[:tolerance_applicable]

      bounds = component[:bounds]
      return true unless bounds

      3.times.all? do |axis|
        bounds[:max][axis].to_f - bounds[:min][axis].to_f > overlap_tolerance
      end
    end

    def valid_overlap_tolerance(value)
      tolerance = value.nil? ? LINEAR_TOLERANCE_INCHES : Float(value)
      unless tolerance.finite? && tolerance.positive?
        raise ArgumentError, 'Overlap tolerance must be finite and positive.'
      end

      tolerance
    end

    def closed_face_component?(faces)
      lookup = Array(faces).each_with_object({}) { |face, memo| memo[face.object_id] = true }
      edges = Array(faces).flat_map { |face| face.respond_to?(:edges) ? Array(face.edges) : [] }.uniq
      return false if edges.empty?

      edges.all? do |edge|
        edge.respond_to?(:faces) &&
          Array(edge.faces).count { |face| lookup[face.object_id] } == 2
      end
    end

    def face_component_volume(faces, transformation)
      triangles = Array(faces).flat_map do |face|
        mesh = face.mesh(0)
        1.upto(mesh.count_polygons).flat_map do |index|
          polygon = Array(mesh.polygon_points_at(index)).map do |point|
            transform_point(point, transformation)
          end
          next [] if polygon.length < 3

          1.upto(polygon.length - 2).map do |offset|
            [polygon[0], polygon[offset], polygon[offset + 1]]
          end
        end
      end
      return 0.0 if triangles.empty?

      origin = triangles.first.first
      signed_volume = triangles.sum do |first, second, third|
        tetrahedron_signed_volume(first, second, third, origin)
      end
      volume = signed_volume.abs
      volume.finite? ? volume : 0.0
    end

    def tetrahedron_signed_volume(first, second, third, origin)
      ax = first.x.to_f - origin.x.to_f
      ay = first.y.to_f - origin.y.to_f
      az = first.z.to_f - origin.z.to_f
      bx = second.x.to_f - origin.x.to_f
      by = second.y.to_f - origin.y.to_f
      bz = second.z.to_f - origin.z.to_f
      cx = third.x.to_f - origin.x.to_f
      cy = third.y.to_f - origin.y.to_f
      cz = third.z.to_f - origin.z.to_f
      (
        ax * (by * cz - bz * cy) -
        ay * (bx * cz - bz * cx) +
        az * (bx * cy - by * cx)
      ) / 6.0
    end

    def manifold?(entity)
      definition = entity.definition if entity.respond_to?(:definition)
      return definition.manifold? if definition&.respond_to?(:manifold?)
      return entity.manifold? if entity.respond_to?(:manifold?)

      false
    rescue StandardError
      false
    end

    def overlay_geometry(entity, parent_transformation = nil, component_faces = nil)
      definition = entity.definition if entity.respond_to?(:definition)
      entities = definition.entities if definition&.respond_to?(:entities)
      return nil unless entities

      transformation = entity.transformation if entity.respond_to?(:transformation)
      transformation = compose_transformation(parent_transformation, transformation)
      triangles = []
      lines = []

      faces = component_faces || entities.to_a.select { |child| child.typename.to_s == 'Face' }
      edges = if component_faces
                Array(component_faces).flat_map do |face|
                  face.respond_to?(:edges) ? Array(face.edges) : []
                end.uniq
              else
                entities.to_a.select { |child| child.typename.to_s == 'Edge' }
              end
      Array(faces).each do |face|
        append_face_triangles(triangles, face, transformation)
      end
      edges.each do |edge|
        append_edge_line(lines, edge, transformation)
      end

      points = triangles + lines
      return nil if triangles.empty? || points.empty?

      {
        triangles: triangles,
        lines: lines,
        bounds: point_bounds(points)
      }
    rescue StandardError => e
      puts '[SeoulSpace Verify] Overlap Geometry Warning'
      puts "Message: SketchUp overlap geometry를 만들 수 없습니다: #{e.message}"
      nil
    end

    def append_face_triangles(target, face, transformation)
      mesh = face.mesh(0)
      1.upto(mesh.count_polygons) do |index|
        polygon = Array(mesh.polygon_points_at(index)).map do |point|
          transform_point(point, transformation)
        end
        next if polygon.length < 3

        1.upto(polygon.length - 2) do |offset|
          target.concat([polygon[0], polygon[offset], polygon[offset + 1]])
        end
      end
    end

    def append_edge_line(target, edge, transformation)
      return unless edge.respond_to?(:start) && edge.respond_to?(:end)

      target << transform_point(edge.start.position, transformation)
      target << transform_point(edge.end.position, transformation)
    end

    def point_bounds(points)
      coordinates = points.map { |point| [point.x.to_f, point.y.to_f, point.z.to_f] }
      {
        min: 3.times.map { |axis| coordinates.map { |row| row[axis] }.min },
        max: 3.times.map { |axis| coordinates.map { |row| row[axis] }.max }
      }
    end

    def merge_overlay_geometries(geometries)
      valid = Array(geometries).compact
      return nil if valid.empty?

      triangles = valid.flat_map { |geometry| Array(geometry[:triangles]) }
      lines = valid.flat_map { |geometry| Array(geometry[:lines]) }
      return nil if triangles.empty?

      {
        triangles: triangles,
        lines: lines,
        bounds: point_bounds(triangles + lines)
      }
    end

    def entity_transformation(entity)
      entity.transformation if entity&.respond_to?(:transformation)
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

    def erase_temporary_entities(entities)
      Array(entities).compact.uniq.each do |entity|
        next if entity.respond_to?(:valid?) && !entity.valid?

        entity.erase! if entity.respond_to?(:erase!)
      rescue StandardError
        nil
      end
    end

    def erase_tagged_workspaces(target_entities)
      return unless target_entities&.respond_to?(:to_a)

      target_entities.to_a.each do |entity|
        next unless temporary_workspace?(entity)
        next if entity.respond_to?(:valid?) && !entity.valid?

        entity.erase! if entity.respond_to?(:erase!)
      rescue StandardError
        nil
      end
    end

    def temporary_workspace?(entity)
      return false unless entity.respond_to?(:get_attribute)

      entity.get_attribute(ATTRIBUTE_DICTIONARY, 'temporary', false) == true
    rescue StandardError
      false
    end

    def failure(message)
      {
        ok: false,
        overlap: false,
        volume_in3: 0.0,
        volume_mm3: 0.0,
        message: message
      }
    end
  end
end
