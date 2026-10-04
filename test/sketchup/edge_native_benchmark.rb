# frozen_string_literal: true
# encoding: UTF-8

require 'base64'

module SeoulSpaceVerify
  module EdgeNativeBenchmark
    extend self

    ROOT_NAME = 'SSV Edge Native Benchmark'
    ATTRIBUTE_DICTIONARY = 'seoul_space_verify_edge_benchmark'
    GRID_SIZE = 16
    UNNECESSARY_GRID_COUNT = 10
    SOFT_GRID_COUNT = 4

    def build!
      model = Sketchup.active_model
      model.start_operation('Build Edge Native Benchmark', true)
      remove_existing_root(model)
      materials = benchmark_materials(model)
      root = model.active_entities.add_group
      root.name = ROOT_NAME
      root.set_attribute(ATTRIBUTE_DICTIONARY, 'root', true)

      UNNECESSARY_GRID_COUNT.times do |index|
        group = root.entities.add_group
        group.name = format('Unnecessary Grid %02d', index + 1)
        build_grid_solid(group.entities, GRID_SIZE, GRID_SIZE, materials.fetch(:red))
        group.transform!(Geom::Transformation.translation([index * 22.0, 0.0, 0.0]))
      end

      SOFT_GRID_COUNT.times do |index|
        group = root.entities.add_group
        group.name = format('Soft Grid %02d', index + 1)
        grid = build_grid_solid(group.entities, GRID_SIZE, GRID_SIZE, materials.fetch(:red))
        grid.fetch(:top_faces).each_with_index do |face, face_index|
          face.material = face_index.even? ? materials.fetch(:red) : materials.fetch(:blue)
        end
        soften_material_boundaries(group.entities)
        group.transform!(Geom::Transformation.translation([index * 22.0, 24.0, 0.0]))
      end

      textured_candidates = build_classification_cases(root, materials)
      shared_instances = build_shared_definition_cases(model, root, materials)
      build_excluded_cases(root)
      root.set_attribute(ATTRIBUTE_DICTIONARY, 'textured_candidates', textured_candidates)
      root.set_attribute(ATTRIBUTE_DICTIONARY, 'shared_instances', shared_instances)
      model.commit_operation
      model.active_view.invalidate
      stats(root)
    rescue StandardError
      model.abort_operation if model
      raise
    end

    def root
      Sketchup.active_model.active_entities.grep(Sketchup::Group).find do |entity|
        entity.valid? && entity.get_attribute(ATTRIBUTE_DICTIONARY, 'root', false)
      end
    end

    def stats(target = root)
      raise 'Edge benchmark root is missing.' unless target&.valid?

      leaves = leaf_containers(target)
      solids = leaves.select { |entity| solid?(entity) }
      definitions = solids.map { |entity| entity.definition }.uniq
      shared_definitions = definitions.select do |definition|
        solids.count { |entity| entity.definition == definition } > 1
      end
      {
        root_persistent_id: target.persistent_id,
        solid_count: solids.length,
        unique_geometry_count: definitions.length,
        face_count: definitions.sum { |definition| definition.entities.grep(Sketchup::Face).length },
        edge_count: definitions.sum { |definition| definition.entities.grep(Sketchup::Edge).length },
        shared_component_instance_count: solids.count do |entity|
          entity.is_a?(Sketchup::ComponentInstance) && shared_definitions.include?(entity.definition)
        end,
        textured_edge_candidate_count: target.get_attribute(ATTRIBUTE_DICTIONARY, 'textured_candidates', 0).to_i
      }
    end

    def benchmark_ruby!(measured_runs = 5)
      target = root
      raise 'Edge benchmark root is missing.' unless target&.valid?

      run_edge_inspection(target)
      runs = measured_runs.times.map do
        GC.start
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        result = run_edge_inspection(target)
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        { elapsed: elapsed, counts: result_counts(result) }
      end
      summarize('ruby', runs, stats(target))
    end

    def benchmark_native!(measured_runs = 5)
      target = root
      raise 'Edge benchmark root is missing.' unless target&.valid?

      warmup = run_edge_inspection_details(target)
      raise "Native warm-up used #{warmup[:backend].inspect}." unless warmup[:backend] == :native

      runs = measured_runs.times.map do
        GC.start
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        details = run_edge_inspection_details(target)
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        raise "Native benchmark used #{details[:backend].inspect}." unless details[:backend] == :native

        { elapsed: elapsed, counts: result_counts(details.fetch(:result)), timings: details.fetch(:timings) }
      end
      summary = summarize('native', runs, stats(target))
      summary[:breakdown_average] = average_breakdown(runs)
      summary[:fallback_used] = false
      summary
    end

    private

    def remove_existing_root(model)
      existing = model.active_entities.grep(Sketchup::Group).select do |entity|
        entity.valid? && entity.get_attribute(ATTRIBUTE_DICTIONARY, 'root', false)
      end
      model.active_entities.erase_entities(existing) unless existing.empty?
    end

    def benchmark_materials(model)
      red = material(model, 'SSV Edge Benchmark Red', [210, 70, 60])
      blue = material(model, 'SSV Edge Benchmark Blue', [55, 105, 210])
      textured = material(model, 'SSV Edge Benchmark Texture', [255, 255, 255])
      texture_path = File.join(Sketchup.temp_dir, 'ssv_edge_benchmark_texture.png')
      unless File.file?(texture_path)
        png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
        File.binwrite(texture_path, Base64.decode64(png))
      end
      textured.texture = texture_path unless textured.texture
      { red: red, blue: blue, textured: textured }
    end

    def material(model, name, color)
      result = model.materials[name] || model.materials.add(name)
      result.color = color
      result
    end

    def build_grid_solid(entities, nx, ny, material)
      top_faces = []
      bottom_faces = []
      nx.times do |x|
        ny.times do |y|
          top = entities.add_face(
            [x, y, 1], [x + 1, y, 1], [x + 1, y + 1, 1], [x, y + 1, 1]
          )
          bottom = entities.add_face(
            [x, y + 1, 0], [x + 1, y + 1, 0], [x + 1, y, 0], [x, y, 0]
          )
          top_faces << top
          bottom_faces << bottom
        end
      end
      nx.times do |x|
        entities.add_face([x, 0, 0], [x + 1, 0, 0], [x + 1, 0, 1], [x, 0, 1])
        entities.add_face([x + 1, ny, 0], [x, ny, 0], [x, ny, 1], [x + 1, ny, 1])
      end
      ny.times do |y|
        entities.add_face([0, y + 1, 0], [0, y, 0], [0, y, 1], [0, y + 1, 1])
        entities.add_face([nx, y, 0], [nx, y + 1, 0], [nx, y + 1, 1], [nx, y, 1])
      end
      entities.grep(Sketchup::Face).each { |face| face.material = material }
      { top_faces: top_faces, bottom_faces: bottom_faces }
    end

    def soften_material_boundaries(entities)
      entities.grep(Sketchup::Edge).each do |edge|
        next unless edge.faces.length == 2
        next if edge.faces[0].material == edge.faces[1].material

        edge.soft = true
      end
    end

    def build_classification_cases(root, materials)
      origin_x = 0.0
      cases = [
        [:same_mapping, false],
        [:integer_offset, false],
        [:non_integer_offset, true],
        [:scale, true],
        [:rotation, true],
        [:mirror, true]
      ]
      cases.each_with_index do |(kind, soft), index|
        group = root.entities.add_group
        group.name = "Textured #{kind}"
        grid = build_grid_solid(group.entities, 2, 1, materials.fetch(:textured))
        left, right = grid.fetch(:top_faces)
        position_texture(left, materials.fetch(:textured), :same_mapping, origin_x)
        position_texture(right, materials.fetch(:textured), kind, origin_x)
        edge = (left.edges & right.edges).first
        edge.soft = true if soft
        group.transform!(Geom::Transformation.translation([index * 4.0, 48.0, 0.0]))
      end

      boundary = root.entities.add_group
      boundary.name = 'Material Boundary'
      grid = build_grid_solid(boundary.entities, 2, 1, materials.fetch(:red))
      grid.fetch(:top_faces).last.material = materials.fetch(:blue)
      (grid.fetch(:top_faces)[0].edges & grid.fetch(:top_faces)[1].edges).first.material = materials.fetch(:blue)
      boundary.transform!(Geom::Transformation.translation([28.0, 48.0, 0.0]))
      cases.length
    end

    def position_texture(face, material, mapping_kind, origin_x)
      points = face.outer_loop.vertices.map(&:position)
      mapping = points.flat_map do |point|
        x = point.x - origin_x
        y = point.y
        u, v = case mapping_kind
               when :integer_offset then [x + 1.0, y]
               when :non_integer_offset then [x + 0.25, y]
               when :scale then [x * 2.0, y]
               when :rotation then [y, -x]
               when :mirror then [-x, y]
               else [x, y]
               end
        [point, Geom::Point3d.new(u, v, 0.0)]
      end
      face.position_material(material, mapping, true)
    end

    def build_shared_definition_cases(model, root, materials)
      definition = model.definitions.add('SSV Edge Shared Material Variant')
      grid = build_grid_solid(definition.entities, 2, 1, materials.fetch(:red))
      left, right = grid.fetch(:top_faces)
      right.material = nil
      shared = (left.edges & right.edges).first
      shared.soft = true
      first = root.entities.add_instance(definition, Geom::Transformation.translation([36.0, 48.0, 0.0]))
      second = root.entities.add_instance(definition, Geom::Transformation.translation([40.0, 48.0, 0.0]))
      first.name = 'Shared Inherited Red'
      second.name = 'Shared Inherited Blue'
      first.material = materials.fetch(:red)
      second.material = materials.fetch(:blue)
      2
    end

    def build_excluded_cases(root)
      non_solid = root.entities.add_group
      non_solid.name = 'Excluded Non Solid'
      non_solid.entities.add_face([0, 0, 0], [2, 0, 0], [2, 2, 0], [0, 2, 0])
      non_solid.transform!(Geom::Transformation.translation([46.0, 48.0, 0.0]))
      root.entities.add_edges([50.0, 48.0, 0.0], [55.0, 48.0, 0.0])
    end

    def leaf_containers(container)
      entities = container.respond_to?(:entities) ? container.entities : container.definition.entities
      children = entities.grep(Sketchup::Group) + entities.grep(Sketchup::ComponentInstance)
      return [container] if children.empty?

      children.flat_map { |child| leaf_containers(child) }
    end

    def solid?(entity)
      entity.respond_to?(:manifold?) && entity.manifold?
    end

    def run_edge_inspection(target)
      SeoulSpaceVerify::ModelingInspector.new.inspect(target, [], ['edge'])
    end

    def run_edge_inspection_details(target)
      inspector = SeoulSpaceVerify::ModelingInspector.new
      result = inspector.inspect(target, [], ['edge'])
      { result: result, backend: inspector.last_edge_backend, timings: inspector.edge_native_timings }
    end

    def average_breakdown(runs)
      keys = %i[ruby_snapshot load_batch native_calculation result_processing]
      averages = keys.to_h do |key|
        values = runs.map { |run| run.fetch(:timings).fetch(key, 0.0).to_f }
        [key, values.sum / values.length]
      end
      averages[:total] = runs.sum { |run| run.fetch(:elapsed) } / runs.length
      averages[:worker_count] = runs.last.fetch(:timings).fetch(:worker_count, 0).to_i
      averages
    end

    def result_counts(result)
      edge_rule = result.fetch(:rules).find { |rule| rule[:id].to_s == 'edge' }
      Array(edge_rule && edge_rule[:checks]).to_h do |check|
        [check[:id].to_s, check[:count].to_i]
      end.slice('edge_material', 'soft_edge', 'unnecessary_edge')
    end

    def summarize(mode, runs, model_stats)
      values = runs.map { |run| run.fetch(:elapsed) }
      sorted = values.sort
      {
        mode: mode,
        stats: model_stats,
        runs: runs,
        minimum: values.min,
        maximum: values.max,
        average: values.sum / values.length,
        median: sorted[sorted.length / 2],
        counts_consistent: runs.map { |run| run.fetch(:counts) }.uniq.length == 1,
        counts: runs.last.fetch(:counts)
      }
    end
  end
end
