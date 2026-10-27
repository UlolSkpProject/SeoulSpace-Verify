# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/inspectors/sketchup_solid_overlap_verifier'

class SketchupSolidOverlapVerifierTest < Minitest::Test
  Point = Struct.new(:x, :y, :z) do
    def transform(transformation)
      transformation.call(self)
    end
  end

  class Translation
    def initialize(x, y, z)
      @offset = [x, y, z]
    end

    def call(point)
      Point.new(
        point.x + @offset[0],
        point.y + @offset[1],
        point.z + @offset[2]
      )
    end

    def *(other)
      origin = other.call(Point.new(0, 0, 0))
      call(origin).then { |point| Translation.new(point.x, point.y, point.z) }
    end
  end

  class Bounds
    attr_reader :min, :max

    def initialize(minimum, maximum)
      @minimum = minimum
      @maximum = maximum
      @min = minimum
      @max = maximum
    end

    def corner(index)
      Point.new(
        (index & 1).zero? ? @minimum.x : @maximum.x,
        (index & 2).zero? ? @minimum.y : @maximum.y,
        (index & 4).zero? ? @minimum.z : @maximum.z
      )
    end
  end

  Definition = Struct.new(:bounds)
  Group = Struct.new(:definition)

  Vertex = Struct.new(:position)
  Edge = Struct.new(:start, :end) do
    def typename
      'Edge'
    end
  end
  Face = Struct.new(:polygon_mesh) do
    def typename
      'Face'
    end

    def mesh(_flags)
      polygon_mesh
    end
  end
  class PolygonMesh
    attr_reader :polygons

    def initialize(polygons = [])
      @polygons = polygons.dup
    end

    def add_polygon(polygon)
      @polygons << polygon
    end

    def count_polygons
      polygons.length
    end

    def polygon_points_at(index)
      polygons.fetch(index - 1)
    end
  end
  GeometryDefinition = Struct.new(:entities)

  class ClosedFace
    attr_accessor :edges

    def initialize(points)
      @mesh = PolygonMesh.new([points])
      @edges = []
    end

    def typename
      'Face'
    end

    def mesh(_flags)
      @mesh
    end
  end

  class ClosedEdge
    attr_reader :start, :end, :faces

    def initialize(first, second, faces)
      @start = Vertex.new(first)
      @end = Vertex.new(second)
      @faces = faces
    end

    def typename
      'Edge'
    end
  end

  class ShellFace
    attr_accessor :edges
    attr_reader :loops, :outer_loop

    def initialize(bounds)
      minimum = bounds.min
      maximum = bounds.max
      vertices = [
        Vertex.new(Point.new(minimum.x, minimum.y, minimum.z)),
        Vertex.new(Point.new(maximum.x, minimum.y, minimum.z)),
        Vertex.new(Point.new(maximum.x, maximum.y, maximum.z)),
        Vertex.new(Point.new(minimum.x, maximum.y, maximum.z))
      ]
      @outer_loop = ShellLoop.new(vertices, true)
      @loops = [@outer_loop]
      @edges = []
    end

    def typename
      'Face'
    end

  end

  class ShellLoop
    attr_reader :vertices

    def initialize(vertices, outer)
      @vertices = vertices
      @outer = outer
    end

    def outer?
      @outer
    end
  end

  class ShellEdge
    attr_reader :faces

    def initialize(faces)
      @faces = faces
    end

    def typename
      'Edge'
    end
  end

  ShellSpec = Struct.new(:id, :bounds)

  class MultiShellDefinition
    attr_reader :entities

    def initialize(shells)
      @entities = shells.flat_map do |shell|
        face = ShellFace.new(shell.bounds)
        edge = ShellEdge.new([face])
        face.edges = [edge]
        [face, edge]
      end
    end
  end

  class ShellDefinition
    attr_reader :id, :bounds

    def initialize(id, bounds)
      @id = id
      @bounds = bounds
    end

    def manifold?
      true
    end
  end

  class ShellOperand
    attr_accessor :definition
    attr_reader :entities, :transformation

    def initialize(target)
      @target = target
      @entities = ShellBuildEntities.new(self, target)
      @transformation = Translation.new(0, 0, 0)
    end

    def intersect(other)
      pair = [definition.id, other.definition.id]
      @target.boolean_pairs << pair
      @target.results[pair]
    end
  end

  class ShellBuildEntities
    attr_reader :face_count

    def initialize(group, target)
      @group = group
      @target = target
      @face_count = 0
      @points = []
    end

    def build
      yield self
      coordinates = @points.map { |point| [point.x, point.y, point.z] }
      minimum = 3.times.map { |axis| coordinates.map { |row| row[axis] }.min }
      maximum = 3.times.map { |axis| coordinates.map { |row| row[axis] }.max }
      spec = @target.specs.find do |candidate|
        [candidate.bounds.min.x, candidate.bounds.min.y, candidate.bounds.min.z] == minimum &&
          [candidate.bounds.max.x, candidate.bounds.max.y, candidate.bounds.max.z] == maximum
      end
      return unless spec

      @group.definition = ShellDefinition.new(spec.id, spec.bounds)
    end

    def add_face(outer_loop, holes: [])
      @points.concat(outer_loop)
      @points.concat(holes.flatten(1))
      @face_count += 1
      Object.new
    end
  end

  class ShellTargetEntities
    attr_reader :boolean_pairs, :groups, :results, :specs

    def initialize(specs, results)
      @specs = specs
      @results = results
      @boolean_pairs = []
      @groups = []
    end

    def add_group
      ShellOperand.new(self).tap { |group| @groups << group }
    end
  end

  ShellInspector = SeoulSpaceVerify::SketchupSolidOverlapVerifier

  class SessionShellGroup
    attr_accessor :definition
    attr_reader :entities, :transformation, :attributes, :erased

    def initialize(target, definition = nil, transformation = nil)
      @target = target
      @definition = definition
      @transformation = transformation || Translation.new(0, 0, 0)
      @entities = ShellBuildEntities.new(self, target)
      @attributes = {}
      @erased = false
    end

    def make_unique; end

    def set_attribute(dictionary, key, value)
      @attributes[[dictionary, key]] = value
    end

    def intersect(other)
      pair = [definition.id, other.definition.id]
      @target.boolean_pairs << pair
      @target.results[pair]
    end

    def valid?
      !@erased
    end

    def erase!
      @erased = true
    end
  end

  class SessionWorkspaceEntities
    attr_reader :source_groups

    def initialize(target)
      @target = target
      @source_groups = []
    end

    def add_group
      SessionShellGroup.new(@target).tap { |group| @source_groups << group }
    end

    def add_instance(definition, transformation)
      SessionShellGroup.new(@target, definition, transformation)
    end
  end

  class SessionWorkspace
    attr_accessor :name, :hidden
    attr_reader :entities, :transformation, :attributes, :erased

    def initialize(target)
      @entities = SessionWorkspaceEntities.new(target)
      @transformation = Translation.new(0, 0, 0)
      @attributes = {}
      @erased = false
    end

    def set_attribute(dictionary, key, value)
      @attributes[[dictionary, key]] = value
    end

    def get_attribute(dictionary, key, default = nil)
      @attributes.fetch([dictionary, key], default)
    end

    def valid?
      !@erased
    end

    def erase!
      @erased = true
    end
  end

  class SessionTargetEntities
    attr_reader :boolean_pairs, :results, :specs, :workspace

    def initialize(specs, results)
      @specs = specs
      @results = results
      @boolean_pairs = []
    end

    def add_group
      raise 'Workspace must be created only once' if @workspace

      @workspace = SessionWorkspace.new(self)
    end

    def to_a
      [@workspace].compact
    end
  end

  class BooleanResult
    attr_reader :volume, :definition, :transformation

    def initialize(volume, manifold: true, definition: nil, transformation: nil)
      @volume = volume
      @manifold = manifold
      @definition = definition
      @transformation = transformation
    end

    def manifold?
      @manifold
    end
  end

  class BooleanCopy
    attr_reader :unique_called

    def initialize(result = nil)
      @result = result
      @unique_called = false
    end

    def make_unique
      @unique_called = true
    end

    def intersect(_other)
      @result
    end
  end

  class TargetEntities
    attr_reader :instances

    def initialize(result)
      @result = result
      @instances = []
    end

    def add_instance(_definition, _transformation)
      copy = BooleanCopy.new(@instances.empty? ? @result : nil)
      @instances << copy
      copy
    end
  end

  class Model
    attr_reader :operations

    def initialize(abort_result: true)
      @operations = []
      @abort_result = abort_result
    end

    def start_operation(name, disable_ui)
      @operations << [:start, name, disable_ui]
      true
    end

    def abort_operation
      @operations << [:abort]
      @abort_result
    end
  end

  def test_bounding_box_phase_keeps_only_pairs_with_positive_3d_extent
    inspector = SeoulSpaceVerify::SketchupSolidOverlapVerifier.new
    identity = ->(point) { point }
    first = context([0, 0, 0], [2, 2, 2], identity)
    overlapping = context([1, 1, 1], [3, 3, 3], identity)
    touching = context([2, 0, 0], [4, 2, 2], identity)

    pairs = inspector.candidate_pairs([first, overlapping, touching])

    assert_includes pairs, [first, overlapping]
    assert_includes pairs, [overlapping, touching]
    refute_includes pairs, [first, touching]
  end

  def test_cross_bounding_box_phase_only_pairs_first_set_with_second_set
    inspector = SeoulSpaceVerify::SketchupSolidOverlapVerifier.new
    identity = ->(point) { point }
    rm_overlapping = context([0, 0, 0], [2, 2, 2], identity)
    rm_separate = context([10, 10, 10], [12, 12, 12], identity)
    modeling_overlapping = context([1, 1, 1], [3, 3, 3], identity)
    modeling_touching = context([2, 0, 0], [4, 2, 2], identity)

    pairs = inspector.candidate_cross_pairs(
      [rm_overlapping, rm_separate],
      [modeling_overlapping, modeling_touching]
    )

    assert_equal [[rm_overlapping, modeling_overlapping]], pairs
  end

  def test_boolean_intersection_uses_disposable_copies_and_aborts_operation
    model = Model.new
    inspector = ShellInspector.new(-> { model })
    target = TargetEntities.new(BooleanResult.new(2.0))
    first = { group: Group.new(:definition_a), transformation: :first }
    second = { group: Group.new(:definition_b), transformation: :second }

    result = inspector.inspect_pair(first, second, target)

    assert result[:ok]
    assert result[:overlap]
    assert_in_delta 2.0 * (25.4**3), result[:volume_mm3]
    assert target.instances.all?(&:unique_called)
    assert_equal [
      [:start, 'Check Modeling Solid Overlap', true],
      [:abort]
    ], model.operations
  end

  def test_disconnected_shells_are_intersected_individually_and_combined
    first_specs = [
      shell_spec(:first_a, [0, 0, 0], [2, 2, 2]),
      shell_spec(:first_b, [10, 10, 10], [12, 12, 12])
    ]
    second_specs = [
      shell_spec(:second_a, [1, 1, 1], [3, 3, 3]),
      shell_spec(:second_b, [11, 11, 11], [13, 13, 13])
    ]
    results = {
      %i[first_a second_a] => geometry_result(1.0, 1),
      %i[first_b second_b] => geometry_result(2.0, 11)
    }
    target = ShellTargetEntities.new(first_specs + second_specs, results)
    model = Model.new
    inspector = ShellInspector.new(-> { model })

    result = inspector.inspect_pair(
      shell_context(first_specs),
      shell_context(second_specs),
      target
    )

    assert result[:ok]
    assert result[:overlap]
    assert_in_delta 3.0, result[:volume_in3]
    assert_equal [
      %i[first_a second_a],
      %i[first_b second_b]
    ], target.boolean_pairs
    assert_equal 6, result[:overlay_geometry][:triangles].length
    assert_equal [1.0, 1.0, 1.0], result[:overlay_geometry][:bounds][:min]
    assert_equal [12.0, 12.0, 11.0], result[:overlay_geometry][:bounds][:max]
  end

  def test_disconnected_shells_do_not_use_the_aggregate_boolean_result
    first_specs = [shell_spec(:wall, [0, 0, 0], [20, 20, 20])]
    second_specs = [
      shell_spec(:column_a, [2, 2, 2], [3, 3, 3]),
      shell_spec(:column_b, [4, 4, 4], [5, 5, 5])
    ]
    target = ShellTargetEntities.new(first_specs + second_specs, {})
    model = Model.new
    inspector = ShellInspector.new(-> { model })

    result = inspector.inspect_pair(
      shell_context(first_specs),
      shell_context(second_specs),
      target
    )

    assert result[:ok]
    refute result[:overlap]
    assert_equal 0.0, result[:volume_in3]
    assert_equal [
      %i[wall column_a],
      %i[wall column_b]
    ], target.boolean_pairs
  end

  def test_intersection_shells_apply_volume_tolerance_before_aggregation
    first_shell = tetrahedron_shell([0, 0, 0], 0.75e-9)
    second_shell = tetrahedron_shell([1, 1, 1], 0.75e-9)
    boolean_result = BooleanResult.new(
      1.5e-9,
      definition: GeometryDefinition.new(first_shell + second_shell)
    )
    inspector = ShellInspector.new(-> { Model.new })
    target = TargetEntities.new(boolean_result)

    result = inspector.inspect_pair(
      { group: Group.new(:definition_a), transformation: :first },
      { group: Group.new(:definition_b), transformation: :second },
      target
    )

    assert result[:ok]
    refute result[:overlap]
    assert_equal 0.0, result[:volume_in3]
    assert_nil result[:overlay_geometry]
  end

  def test_intersection_shells_apply_overlap_tolerance_before_aggregation
    shell_volume = (0.04**3) / 6.0
    first_shell = tetrahedron_shell([0, 0, 0], shell_volume)
    second_shell = tetrahedron_shell([1, 1, 1], shell_volume)
    boolean_result = BooleanResult.new(
      shell_volume * 2.0,
      definition: GeometryDefinition.new(first_shell + second_shell)
    )
    inspector = ShellInspector.new(-> { Model.new })
    target = TargetEntities.new(boolean_result)

    result = inspector.inspect_pair(
      { group: Group.new(:definition_a), transformation: :first },
      { group: Group.new(:definition_b), transformation: :second },
      target,
      nil,
      overlap_tolerance_inches: 0.05
    )

    assert result[:ok]
    refute result[:overlap]
    assert_equal 0.0, result[:volume_in3]
    assert_nil result[:overlay_geometry]
  end

  def test_intersection_shells_keep_only_components_above_volume_tolerance
    retained_shell = tetrahedron_shell([0, 0, 0], 2.0e-9)
    ignored_shell = tetrahedron_shell([1, 1, 1], 0.75e-9)
    boolean_result = BooleanResult.new(
      2.75e-9,
      definition: GeometryDefinition.new(retained_shell + ignored_shell)
    )
    inspector = ShellInspector.new(-> { Model.new })
    target = TargetEntities.new(boolean_result)

    result = inspector.inspect_pair(
      { group: Group.new(:definition_a), transformation: :first },
      { group: Group.new(:definition_b), transformation: :second },
      target
    )

    assert result[:overlap]
    assert_in_delta 2.0e-9, result[:volume_in3], 1.0e-15
    assert_equal 12, result[:overlay_geometry][:triangles].length
    assert result[:overlay_geometry][:bounds][:max].all? { |coordinate| coordinate < 1.0 }
  end

  def test_session_copies_all_shells_once_and_tags_their_sources
    first_specs = [shell_spec(:first, [0, 0, 0], [2, 2, 2])]
    second_specs = [shell_spec(:second, [1, 1, 1], [3, 3, 3])]
    target = SessionTargetEntities.new(
      first_specs + second_specs,
      { %i[first second] => geometry_result(1.0, 1) }
    )
    first = shell_context(first_specs).merge(path: %w[Modeling First])
    second = shell_context(second_specs).merge(path: %w[Modeling Second])
    model = Model.new
    inspector = ShellInspector.new(-> { model })

    inspector.begin_session([first, second], target)
    assert_empty target.workspace.entities.source_groups
    result = inspector.inspect_pair(first, second, target)

    assert result[:ok]
    assert result[:overlap]
    assert_equal [%i[first second]], target.boolean_pairs
    assert_equal 2, target.workspace.entities.source_groups.length
    assert target.workspace.entities.source_groups.all? do |group|
      group.entities.face_count == 1
    end
    source_paths = target.workspace.entities.source_groups.map do |group|
      group.attributes.fetch([
        SeoulSpaceVerify::SketchupSolidOverlapVerifier::ATTRIBUTE_DICTIONARY,
        'source_path'
      ])
    end
    assert_equal ['Modeling > First', 'Modeling > Second'], source_paths
    assert target.workspace.hidden
    assert_equal [[:start, 'Check Modeling Solid Overlap', true]], model.operations

    assert inspector.end_session
    assert target.workspace.erased
    assert_equal [
      [:start, 'Check Modeling Solid Overlap', true],
      [:abort]
    ], model.operations
  end

  def test_session_releases_lazy_shells_between_rm_categories
    first_specs = [shell_spec(:first, [0, 0, 0], [2, 2, 2])]
    second_specs = [shell_spec(:second, [1, 1, 1], [3, 3, 3])]
    target = SessionTargetEntities.new(
      first_specs + second_specs,
      { %i[first second] => geometry_result(1.0, 1) }
    )
    first = shell_context(first_specs)
    second = shell_context(second_specs)
    inspector = ShellInspector.new(-> { Model.new })

    inspector.begin_session([first, second], target)
    inspector.inspect_pair(first, second, target)
    created = target.workspace.entities.source_groups.dup

    assert_equal 2, created.length
    assert inspector.release_contexts([first, second])
    assert created.all?(&:erased)

    inspector.inspect_pair(first, second, target)
    assert_equal 4, target.workspace.entities.source_groups.length
  ensure
    inspector&.end_session
  end

  def test_session_cleanup_erases_workspace_even_when_abort_reports_success
    specs = [shell_spec(:first, [0, 0, 0], [2, 2, 2])]
    target = SessionTargetEntities.new(specs, {})
    context = shell_context(specs)
    model = Model.new(abort_result: true)
    inspector = ShellInspector.new(-> { model })

    inspector.begin_session([context], target)
    refute target.workspace.erased

    assert inspector.end_session

    assert target.workspace.erased
    assert_equal [[:start, 'Check Modeling Solid Overlap', true], [:abort]], model.operations
  end

  def test_negative_volume_from_non_manifold_result_is_not_overlap
    model = Model.new
    inspector = SeoulSpaceVerify::SketchupSolidOverlapVerifier.new(-> { model })
    target = TargetEntities.new(BooleanResult.new(-1.0, manifold: false))
    first = { group: Group.new(:definition_a), transformation: :first }
    second = { group: Group.new(:definition_b), transformation: :second }

    result = inspector.inspect_pair(first, second, target)

    assert result[:ok]
    refute result[:overlap]
    assert_equal 0.0, result[:volume_in3]
    assert_equal 0.0, result[:volume_mm3]
  end

  def test_positive_volume_from_non_manifold_result_is_not_overlap
    model = Model.new
    inspector = SeoulSpaceVerify::SketchupSolidOverlapVerifier.new(-> { model })
    target = TargetEntities.new(BooleanResult.new(2.0, manifold: false))
    first = { group: Group.new(:definition_a), transformation: :first }
    second = { group: Group.new(:definition_b), transformation: :second }

    result = inspector.inspect_pair(first, second, target)

    assert result[:ok]
    refute result[:overlap]
  end

  def test_overlap_mesh_is_copied_before_temporary_result_is_aborted
    points = [
      Point.new(1, 2, 3),
      Point.new(4, 2, 3),
      Point.new(1, 6, 3)
    ]
    face = Face.new(PolygonMesh.new([points]))
    edges = [
      Edge.new(Vertex.new(points[0]), Vertex.new(points[1])),
      Edge.new(Vertex.new(points[1]), Vertex.new(points[2])),
      Edge.new(Vertex.new(points[2]), Vertex.new(points[0]))
    ]
    boolean_result = BooleanResult.new(
      1.0,
      definition: GeometryDefinition.new([face] + edges)
    )
    model = Model.new
    inspector = SeoulSpaceVerify::SketchupSolidOverlapVerifier.new(-> { model })
    target = TargetEntities.new(boolean_result)
    first = { group: Group.new(:definition_a), transformation: :first }
    second = { group: Group.new(:definition_b), transformation: :second }

    geometry = inspector.inspect_pair(first, second, target)[:overlay_geometry]

    assert_equal 3, geometry[:triangles].length
    assert_equal 6, geometry[:lines].length
    assert_equal [1.0, 2.0, 3.0], geometry[:bounds][:min]
    assert_equal [4.0, 6.0, 3.0], geometry[:bounds][:max]
  end

  def test_overlap_mesh_is_transformed_from_edit_context_to_world_coordinates
    local_points = [
      Point.new(0, 0, 0),
      Point.new(1, 0, 0),
      Point.new(0, 1, 0)
    ]
    face = Face.new(PolygonMesh.new([local_points]))
    boolean_result = BooleanResult.new(
      1.0,
      definition: GeometryDefinition.new([face]),
      transformation: Translation.new(10, 20, 30)
    )
    model = Model.new
    inspector = SeoulSpaceVerify::SketchupSolidOverlapVerifier.new(-> { model })
    target = TargetEntities.new(boolean_result)
    first = { group: Group.new(:definition_a), transformation: :first }
    second = { group: Group.new(:definition_b), transformation: :second }

    result = inspector.inspect_pair(
      first,
      second,
      target,
      Translation.new(100, 200, 300)
    )

    assert_equal [110.0, 220.0, 330.0], result[:overlay_geometry][:bounds][:min]
    assert_equal [111.0, 221.0, 330.0], result[:overlay_geometry][:bounds][:max]
  end

  def test_overlay_geometry_failure_is_logged
    inspector = SeoulSpaceVerify::SketchupSolidOverlapVerifier.new
    definition = Object.new
    definition.define_singleton_method(:entities) { raise 'geometry failed' }
    entity = Object.new
    entity.define_singleton_method(:definition) { definition }

    output, = capture_io do
      geometry = inspector.send(:overlay_geometry, entity)
      assert_nil geometry
    end

    assert_includes output, '[SeoulSpace Verify] Overlap Geometry Warning'
    assert_includes output, 'SketchUp overlap geometry를 만들 수 없습니다: geometry failed'
  end

  private

  def shell_spec(id, minimum, maximum)
    ShellSpec.new(
      id,
      Bounds.new(Point.new(*minimum), Point.new(*maximum))
    )
  end

  def shell_context(specs)
    {
      group: Group.new(MultiShellDefinition.new(specs)),
      transformation: Translation.new(0, 0, 0)
    }
  end

  def geometry_result(volume, offset)
    points = [
      Point.new(offset, offset, offset),
      Point.new(offset + 1, offset, offset),
      Point.new(offset, offset + 1, offset)
    ]
    BooleanResult.new(
      volume,
      definition: GeometryDefinition.new([Face.new(PolygonMesh.new([points]))])
    )
  end

  def tetrahedron_shell(origin, volume)
    side = (volume * 6.0)**(1.0 / 3.0)
    x, y, z = origin
    points = [
      Point.new(x, y, z),
      Point.new(x + side, y, z),
      Point.new(x, y + side, z),
      Point.new(x, y, z + side)
    ]
    face_indices = [
      [0, 2, 1],
      [0, 1, 3],
      [0, 3, 2],
      [1, 2, 3]
    ]
    faces = face_indices.map { |indices| ClosedFace.new(indices.map { |index| points[index] }) }
    edge_faces = Hash.new { |hash, key| hash[key] = [] }
    face_indices.each_with_index do |indices, face_index|
      indices.each_with_index do |first, offset|
        second = indices[(offset + 1) % indices.length]
        edge_faces[[first, second].sort] << faces[face_index]
      end
    end
    edges = edge_faces.map do |(first, second), edge_members|
      ClosedEdge.new(points[first], points[second], edge_members).tap do |edge|
        edge_members.each { |face| face.edges << edge }
      end
    end
    faces + edges
  end

  def context(minimum, maximum, transformation)
    {
      group: Group.new(
        Definition.new(
          Bounds.new(Point.new(*minimum), Point.new(*maximum))
        )
      ),
      leaf: true,
      solid: true,
      transformation: transformation
    }
  end
end
