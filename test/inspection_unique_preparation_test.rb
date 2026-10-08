# frozen_string_literal: true

require 'minitest/autorun'
require 'matrix'
require_relative '../seoul_space_verify/inspectors/modeling_inspector'

class InspectionUniquePreparationTest < Minitest::Test
  Face = Struct.new(:persistent_id, :material, :back_material, keyword_init: true) do
    def typename
      'Face'
    end

    def valid?
      true
    end
  end

  class Definition
    attr_accessor :instances
    attr_reader :entities, :persistent_id

    def initialize(id, entities, solid:)
      @persistent_id = id
      @entities = entities
      @solid = solid
      @instances = []
    end

    def manifold?
      @solid
    end
  end

  class Group
    attr_reader :persistent_id, :definition, :make_unique_count
    attr_accessor :name, :material, :layer

    def initialize(id, name, definition, model: nil, locked: false, fail_unique: false)
      @persistent_id = id
      @name = name
      @definition = definition
      @model = model
      @locked = locked
      @fail_unique = fail_unique
      @make_unique_count = 0
      definition.instances << self
    end

    def typename
      'Group'
    end

    def entities
      definition.entities
    end

    def manifold?
      definition.manifold?
    end

    def make_unique
      @make_unique_count += 1
      raise 'make_unique failed' if @fail_unique

      old_definition = @definition
      old_definition.instances.delete(self)
      copied_entities = old_definition.entities.map do |entity|
        if entity.respond_to?(:clone_geometry)
          entity.clone_geometry
        elsif entity.is_a?(Face)
          Face.new(persistent_id: entity.persistent_id + 10_000)
        elsif entity.is_a?(Group)
          Group.new(entity.persistent_id + 100_000, entity.name, entity.definition, model: @model)
        else
          entity
        end
      end
      copied_entities = GeometryEntities.new(copied_entities) if old_definition.entities.is_a?(GeometryEntities)
      @definition = Definition.new(old_definition.persistent_id + @persistent_id, copied_entities, solid: true)
      @definition.instances << self
      self
    end

    def model
      @model
    end

    def locked?
      @locked
    end

    def hidden?
      false
    end

    def transformation
      nil
    end
  end

  class Component
    attr_reader :persistent_id, :definition, :make_unique_count
    attr_accessor :name, :material, :layer

    def initialize(id, name, definition, solid: false)
      @persistent_id = id
      @name = name
      @definition = definition
      @solid = solid
      @make_unique_count = 0
      definition.instances << self
    end

    def typename
      'ComponentInstance'
    end

    def manifold?
      @solid
    end

    def make_unique
      @make_unique_count += 1
    end

    def hidden?
      false
    end

    def transformation
      nil
    end
  end

  GeometryVertex = Struct.new(:position)

  class GeometryPoint
    attr_reader :x, :y, :z

    def initialize(x, y, z)
      @x, @y, @z = x.to_f, y.to_f, z.to_f
    end

    def to_a
      [x, y, z]
    end

    def transform(matrix)
      self.class.new(*matrix.apply(to_a))
    end

    def -(other)
      self.class.new(x - other.x, y - other.y, z - other.z)
    end

    def distance(other)
      Math.sqrt([x - other.x, y - other.y, z - other.z].sum { |value| value**2 })
    end
  end

  class GeometryTransformation
    attr_reader :matrix, :offset

    def initialize(columns, origin = [0, 0, 0])
      @matrix = Matrix.columns(columns)
      @offset = Vector.elements(origin)
    end

    def to_a
      [*matrix.column(0).to_a, 0, *matrix.column(1).to_a, 0,
       *matrix.column(2).to_a, 0, *offset.to_a, 1]
    end

    def origin
      GeometryPoint.new(*offset.to_a)
    end

    def apply(point)
      (matrix * Vector.elements(point) + offset).to_a
    end

    def inverse
      inverted = matrix.inverse
      self.class.new(inverted.column_vectors.map(&:to_a), (-(inverted * offset)).to_a)
    end

    def *(other)
      multiplied = matrix * other.matrix
      self.class.new(multiplied.column_vectors.map(&:to_a), (matrix * other.offset + offset).to_a)
    end
  end

  class GeometryFace
    attr_reader :vertices

    def initialize(points)
      @vertices = points.map { |point| GeometryVertex.new(GeometryPoint.new(*point)) }
    end

    def typename
      'Face'
    end

    def clone_geometry
      self.class.new(vertices.map { |vertex| vertex.position.to_a })
    end
  end

  # Emulates SketchUp rebuilding a Face during transform_entities.
  class RebuiltGeometryFace < GeometryFace
    attr_accessor :deleted

    def vertices
      raise 'reference to deleted Face' if deleted

      super
    end

    def normal
      first, second, third = vertices.first(3).map(&:position)
      a = second - first
      b = third - first
      cross = [
        a.y * b.z - a.z * b.y,
        a.z * b.x - a.x * b.z,
        a.x * b.y - a.y * b.x
      ]
      magnitude = Math.sqrt(cross.sum { |value| value**2 })
      GeometryPoint.new(*cross.map { |value| value / magnitude })
    end

    def plane
      n = normal
      p = vertices.first.position
      [n.x, n.y, n.z, -(n.x * p.x + n.y * p.y + n.z * p.z)]
    end

    def outer_loop
      Struct.new(:vertices).new(vertices)
    end

    def clone_geometry
      self.class.new(vertices.map { |vertex| vertex.position.to_a })
    end
  end

  class GeometryEntities < Array
    attr_accessor :fail_transform, :after_transform

    def transform_entities(transformation, entities)
      raise 'geometry transform failed' if fail_transform

      vertices = entities.flat_map do |entity|
        entity.respond_to?(:vertices) ? entity.vertices : []
      end.uniq
      vertices.each do |vertex|
        vertex.position = vertex.position.transform(transformation)
      end

      # SketchUp keeps Face front/back orientation stable when applying a
      # reflected affine transformation to an Entities collection.
      if transformation.matrix.determinant.negative?
        entities.each do |entity|
          entity.vertices.reverse! if entity.is_a?(GeometryFace)
        end
      end
      after_transform&.call
      true
    end

    def transform_by_vectors(vertices, vectors)
      raise 'geometry transform failed' if fail_transform

      vertices.zip(vectors).each do |vertex, vector|
        p = vertex.position
        vertex.position = GeometryPoint.new(p.x + vector.x, p.y + vector.y, p.z + vector.z)
      end
      after_transform&.call
      self
    end
  end

  class GeometryGroup < Group
    attr_accessor :transformation

    def initialize(id, name, definition, transformation:, **options)
      super(id, name, definition, **options)
      @transformation = transformation
    end
  end

  class Model
    attr_reader :events

    def initialize
      @events = []
    end

    def start_operation(name, transparent)
      @events << [:start, name, transparent]
    end

    def commit_operation
      @events << [:commit]
    end

    def abort_operation
      @events << [:abort]
    end
  end

  class CapturingOrientationBridge
    attr_reader :entities, :load_count

    def available?
      true
    end

    def load_batch(contexts)
      @load_count = @load_count.to_i + 1
      @contexts = contexts
      @entities = contexts.map { |context| context.fetch(:group).definition.entities.to_a }
      contexts.length
    end

    def start_check; end

    def get_progress
      { current: @contexts.length, total: @contexts.length, completed: true }
    end

    def get_results
      @contexts.to_h { |context| [context[:persistent_id_path], []] }
    end

    def clear_session; end
  end

  class CapturingEdgeBridge
    attr_reader :contexts, :entities

    def available?
      true
    end

    def geometry_key(context)
      Array(context.fetch(:geometry_key)).join("\0")
    end

    def load_batch(contexts)
      @contexts = contexts
      @entities = contexts.map { |context| context.fetch(:group).definition.entities.to_a }
      contexts.group_by { |context| geometry_key(context) }.length
    end

    def start_check; end

    def get_progress
      total = contexts.group_by { |context| geometry_key(context) }.length
      { current: total, total: total, completed: true }
    end

    def get_results
      contexts.group_by { |context| geometry_key(context) }.to_h do |key, _occurrences|
        [key, { unnecessary_edge_count: 0, soft_edge: [] }]
      end
    end

    def get_edge_ids(_type)
      []
    end

    def clear_session; end
  end

  class CapturingDoorInspector
    attr_reader :contexts, :entities

    def prepare(contexts, **_options)
      @contexts = contexts
      @entities = contexts.map { |context| context.fetch(:group).definition.entities.to_a }
      []
    end

    def native_plan?(_value)
      false
    end

    def clear_session; end
  end

  class Catalog
    def normalize_building_type(value)
      value
    end

    def rm_kind(_tag, building_type:)
      building_type && :other
    end

    def modeling_kind(_tag, building_type:)
      building_type && :structure
    end
  end

  class CapturingOverlapInspector
    attr_reader :modeling_entities, :rm_entities

    def load_session(modeling_contexts:, rm_contexts:)
      modeling_contexts = modeling_contexts.select { |context| context[:leaf] && context[:solid] }
      rm_contexts = rm_contexts.select { |context| context[:leaf] && context[:solid] }
      @modeling_entities = modeling_contexts.map { |context| context.fetch(:group).definition.entities.to_a }
      @rm_entities = rm_contexts.map { |context| context.fetch(:group).definition.entities.to_a }
      { modeling: modeling_contexts.length, rm: rm_contexts.length }
    end

    def start_check(type, *_thresholds)
      @type = type
    end

    def progress
      total = if @type == 'modeling_rm'
                modeling_entities.length * rm_entities.length
              else
                count = @type == 'rm' ? rm_entities.length : modeling_entities.length
                count * (count - 1) / 2
              end
      { current: total, total: total, completed: true, overlap_keys: [] }
    end

    def release_solid_pools; end

    def clear_session; end
  end

  def test_scale_bake_preserves_world_vertices_for_nonuniform_mirror_and_shear
    transforms = [
      [[2, 0, 0], [0, 0.5, 0], [0, 0, 3]],
      [[0, 2, 0], [-3, 0, 0], [0, 0, 4]],
      [[-2, 0, 0], [0, 3, 0], [0, 0, 4]],
      [[2, 0, 0], [0.6, 3, 0], [0, 0.4, 4]]
    ]
    transforms.each_with_index do |columns, i|
      model = Model.new
      face = GeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0], [0, 0, 1]])
      original = GeometryTransformation.new(columns, [10, 20, 30])
      solid = GeometryGroup.new(i + 1, 'Solid', Definition.new(i + 100, GeometryEntities.new([face]), solid: true),
                                transformation: original)
      before = face.vertices.map { |vertex| vertex.position.transform(original).to_a }
      result = scale_inspector(model).inspect(root_group(model, [solid]), [], ['solid_leaf'])

      assert result[:ok]
      assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:commit]], model.events
      after = face.vertices.map { |vertex| vertex.position.transform(solid.transformation).to_a }
      assert scale_inspector(model).send(:scale_spatial_match, before, after)
      columns_after = solid.transformation.matrix.column_vectors.map(&:to_a)
      columns_after.each do |column|
        assert_in_delta 1.0, Math.sqrt(column.sum { |value| value**2 }), 1.0e-10
      end
      columns_after.combination(2).each do |a, b|
        assert_in_delta 0, a.zip(b).sum { |x, y| x * y }, 1.0e-10
      end
    end
  end

  def test_scale_spatial_matching_ignores_coordinate_sort_reordering
    target = scale_inspector(Model.new)
    before = [[0.0, 0.0, 0.0], [0.0, 1.0, 0.0], [1.0, 0.0, 0.0]]
    after = [[-0.0002, 1.0, 0.0], [0.0002, 0.0, 0.0], [1.0, 0.0, 0.0]]

    assert_equal [1, 0, 2], target.send(:scale_spatial_match, before, after)
    assert_nil target.send(:scale_spatial_match, [[0.0, 0.0, 0.0]], [[0.0011, 0.0, 0.0]])
    assert_in_delta 0.0011, target.send(
      :scale_max_nearest_error, [[0.0, 0.0, 0.0]], [[0.0011, 0.0, 0.0]]
    ), 1.0e-10
  end

  def test_scale_spatial_matching_reassigns_ambiguous_nearby_points
    target = scale_inspector(Model.new)
    before = [[0.0, 0.0, 0.0], [0.0016, 0.0, 0.0]]
    after = [[0.0008, 0.0, 0.0], [-0.0008, 0.0, 0.0]]

    assert_equal [1, 0], target.send(:scale_spatial_match, before, after)
  end

  def test_scale_bake_accepts_recreated_face_with_small_coordinate_jitter
    model = Model.new
    face = RebuiltGeometryFace.new([[0, 0, 0], [0, 1, 0], [1, 0, 0]])
    entities = GeometryEntities.new([face])
    entities.after_transform = lambda do
      replacement = entities.first.clone_geometry
      old_first = replacement.vertices[0].position
      old_second = replacement.vertices[1].position
      replacement.vertices[0].position = GeometryPoint.new(old_first.x + 0.0002, old_first.y, old_first.z)
      replacement.vertices[1].position = GeometryPoint.new(old_second.x - 0.0002, old_second.y, old_second.z)
      old_third = replacement.vertices[2].position
      replacement.vertices[2].position = GeometryPoint.new(old_third.x, old_third.y, old_third.z + 0.0002)
      replacement.vertices.rotate!
      entities.first.deleted = true
      entities.replace([replacement])
    end
    transformation = GeometryTransformation.new([[2, 0, 0], [0, 3, 0], [0, 0, 4]], [10, 20, 30])
    group = GeometryGroup.new(3, 'Jitter', Definition.new(103, entities, solid: true),
                              transformation: transformation)
    before = face.vertices.map { |vertex| vertex.position.transform(transformation).to_a }

    result = scale_inspector(model).inspect(root_group(model, [group]), [], ['solid_leaf'])

    assert result[:ok]
    assert face.deleted
    assert_raises(RuntimeError) { face.plane }
    current = entities.first.vertices.map do |vertex|
      vertex.position.transform(group.transformation).to_a
    end
    assert_equal 3, current.length
    assert_in_delta 0.0002, scale_inspector(model).send(
      :scale_max_nearest_error, before, current
    ), 1.0e-8
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:commit]], model.events
  end

  def test_scale_bake_reports_group_path_and_actual_maximum_coordinate_error
    model = Model.new
    face = RebuiltGeometryFace.new([[0, 0, 0], [0, 1, 0], [1, 0, 0]])
    entities = GeometryEntities.new([face])
    entities.after_transform = lambda do
      replacement = entities.first.clone_geometry
      old_point = replacement.vertices.first.position
      replacement.vertices.first.position = GeometryPoint.new(old_point.x + 0.01, old_point.y, old_point.z)
      entities.first.deleted = true
      entities.replace([replacement])
    end
    transformation = GeometryTransformation.new([[2, 0, 0], [0, 3, 0], [0, 0, 4]])
    group = GeometryGroup.new(4, 'Displaced', Definition.new(104, entities, solid: true),
                              transformation: transformation)
    error = assert_raises(RuntimeError) do
      scale_inspector(model).begin_inspection(root_group(model, [group]), [], ['solid_leaf'])
    end

    assert_includes error.message, 'Displaced'
    assert_includes error.message, 'ID: 4'
    assert_includes error.message, '경로: 900.4'
    assert_includes error.message, '0.010000000 inch'
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:abort]], model.events
  end

  def test_scale_bake_requeries_faces_replaced_during_vertex_transform
    model = Model.new
    original_face = RebuiltGeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])
    entities = GeometryEntities.new([original_face])
    entities.after_transform = lambda do
      replacement = entities.first.clone_geometry
      entities.first.deleted = true
      entities.replace([replacement])
    end
    transformation = GeometryTransformation.new(
      [[2, 0, 0], [0, 3, 0], [0, 0, 4]], [10, 20, 30]
    )
    group = GeometryGroup.new(1, 'Rebuilt', Definition.new(100, entities, solid: true),
                              transformation: transformation)
    original_world_points = original_face.vertices.map do |vertex|
      vertex.position.transform(transformation).to_a
    end

    result = scale_inspector(model).inspect(root_group(model, [group]), [], ['solid_leaf'])

    assert result[:ok]
    assert original_face.deleted
    assert_raises(RuntimeError) { original_face.plane }
    refute_same original_face, entities.first
    actual_world_points = entities.first.vertices.map do |vertex|
      vertex.position.transform(group.transformation).to_a
    end
    original_world_points.zip(actual_world_points).each do |expected, actual|
      expected.zip(actual).each { |a, b| assert_in_delta a, b, 1.0e-8 }
    end
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:commit]], model.events
  end

  def test_scale_bake_removes_instance_mirror_without_reversing_world_faces
    model = Model.new
    face = RebuiltGeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])
    entities = GeometryEntities.new([face])
    transformation = GeometryTransformation.new([[-2, 0, 0], [0, 3, 0], [0, 0, 4]], [10, 20, 30])
    group = GeometryGroup.new(5, 'Mirrored', Definition.new(105, entities, solid: true),
                              transformation: transformation)
    old_points = face.vertices.map { |vertex| vertex.position.transform(transformation).to_a }
    old_normal = SeoulSpaceVerify::WorldFaceGeometry.world_plane(face, transformation)[:normal]

    result = scale_inspector(model).inspect(root_group(model, [group]), [], ['solid_leaf'])

    assert result[:ok]
    assert_operator transformation.matrix.determinant, :<, 0
    assert_operator group.transformation.matrix.determinant, :>, 0
    group.transformation.matrix.column_vectors.each do |axis|
      assert_in_delta 1.0, Math.sqrt(axis.to_a.sum { |value| value**2 }), 1.0e-10
    end
    new_points = face.vertices.map { |vertex| vertex.position.transform(group.transformation).to_a }
    assert scale_inspector(model).send(:scale_spatial_match, old_points, new_points)
    new_normal = SeoulSpaceVerify::WorldFaceGeometry.world_plane(face, group.transformation)[:normal]
    assert_operator old_normal.zip(new_normal).sum { |a, b| a * b }, :>, 1.0 - 1.0e-10
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:commit]], model.events
  end

  def test_scale_bake_still_rejects_rebuilt_faces_with_reversed_normals
    model = Model.new
    face = RebuiltGeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])
    entities = GeometryEntities.new([face])
    entities.after_transform = lambda do
      replacement = entities.first.clone_geometry
      replacement.vertices.reverse!
      entities.first.deleted = true
      entities.replace([replacement])
    end
    transformation = GeometryTransformation.new([[2, 0, 0], [0, 3, 0], [0, 0, 4]])
    group = GeometryGroup.new(1, 'Reversed', Definition.new(100, entities, solid: true),
                              transformation: transformation)

    error = assert_raises(RuntimeError) do
      scale_inspector(model).begin_inspection(root_group(model, [group]), [], ['solid_leaf'])
    end

    assert_includes error.message, 'Face 형상 또는 방향이 변경되었습니다'
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:abort]], model.events
  end

  def test_shared_scaled_groups_are_unique_before_scale_bake
    model = Model.new
    face = GeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])
    definition = Definition.new(100, GeometryEntities.new([face]), solid: true)
    first = GeometryGroup.new(1, 'First', definition,
                              transformation: GeometryTransformation.new([[2, 0, 0], [0, 3, 0], [0, 0, 1]]))
    second = GeometryGroup.new(2, 'Second', definition,
                               transformation: GeometryTransformation.new([[4, 0, 0], [0, 1, 0], [0, 0, 2]]))
    previous = [first, second].map do |group|
      face.vertices.map { |vertex| vertex.position.transform(group.transformation).to_a }
    end
    result = scale_inspector(model).inspect(root_group(model, [first, second]), [], ['solid_leaf'])

    assert result[:ok]
    assert_equal 1, result[:prepared_unique_group_count]
    refute_same first.definition, second.definition
    [first, second].each_with_index do |group, i|
      current = group.definition.entities.first.vertices.map do |vertex|
        vertex.position.transform(group.transformation).to_a
      end
      previous[i].zip(current).each do |a, b|
        a.zip(b).each { |expected, actual| assert_in_delta expected, actual, 1.0e-8 }
      end
    end
  end

  def test_unit_scaled_solid_is_not_modified
    model = Model.new
    transform = GeometryTransformation.new([[1, 0, 0], [0, 1, 0], [0, 0, 1]], [1, 2, 3])
    group = GeometryGroup.new(1, 'Unit', Definition.new(100, GeometryEntities.new([
      GeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])
    ]), solid: true), transformation: transform)
    assert scale_inspector(model).inspect(root_group(model, [group]), [], ['solid_leaf'])[:ok]
    assert_empty model.events
    assert_same transform, group.transformation
  end

  def test_scale_bake_keeps_parent_transform_and_nested_world_vertices
    model = Model.new
    face = GeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])
    child_transform = GeometryTransformation.new([[2, 0, 0], [0, 3, 0], [0, 0, 4]], [7, 8, 9])
    child = GeometryGroup.new(1, 'Child Solid', Definition.new(200, GeometryEntities.new([face]), solid: true),
                              transformation: child_transform)
    parent_transform = GeometryTransformation.new([[4, 0, 0], [0, 1, 0], [0, 0, 2]], [10, 20, 30])
    parent = GeometryGroup.new(2, 'Parent', Definition.new(201, [child], solid: false),
                               transformation: parent_transform)
    before = face.vertices.map { |vertex| vertex.position.transform(parent_transform * child_transform).to_a }
    result = scale_inspector(model).inspect(root_group(model, [parent]), [], ['solid_leaf'])

    assert result[:ok]
    assert_same parent_transform, parent.transformation
    after_transform = parent.transformation * child.transformation
    after = face.vertices.map { |vertex| vertex.position.transform(after_transform).to_a }
    before.zip(after).each do |old_point, new_point|
      old_point.zip(new_point).each { |expected, actual| assert_in_delta expected, actual, 1.0e-8 }
    end
  end

  def test_scale_normalization_aborts_when_solid_becomes_invalid
    model = Model.new
    entities = GeometryEntities.new([GeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])])
    definition = Definition.new(100, entities, solid: true)
    entities.after_transform = -> { definition.define_singleton_method(:manifold?) { false } }
    transform = GeometryTransformation.new([[2, 0, 0], [0, 1, 0], [0, 0, 1]])
    group = GeometryGroup.new(1, 'Break', definition, transformation: transform)
    assert_raises(RuntimeError) do
      scale_inspector(model).begin_inspection(root_group(model, [group]), [], ['solid_leaf'])
    end
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:abort]], model.events
  end

  def test_scale_normalization_abort_on_locked_group
    model = Model.new
    transform = GeometryTransformation.new([[2, 0, 0], [0, 1, 0], [0, 0, 1]])
    group = GeometryGroup.new(1, 'Locked', Definition.new(100, GeometryEntities.new([
      GeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])
    ]), solid: true), transformation: transform, locked: true)
    assert_raises(RuntimeError) do
      scale_inspector(model).begin_inspection(root_group(model, [group]), [], ['solid_leaf'])
    end
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:abort]], model.events
  end

  def test_scale_normalization_abort_on_singular_transform
    model = Model.new
    transform = GeometryTransformation.new([[0, 0, 0], [0, 1, 0], [0, 0, 1]])
    group = GeometryGroup.new(1, 'Singular', Definition.new(100, GeometryEntities.new([
      GeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])
    ]), solid: true), transformation: transform)
    assert_raises(RuntimeError) do
      scale_inspector(model).begin_inspection(root_group(model, [group]), [], ['solid_leaf'])
    end
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:abort]], model.events
  end

  def test_scale_normalization_abort_when_geometry_transform_fails
    model = Model.new
    entities = GeometryEntities.new([GeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])])
    entities.fail_transform = true
    transform = GeometryTransformation.new([[2, 0, 0], [0, 1, 0], [0, 0, 1]])
    group = GeometryGroup.new(1, 'Fail', Definition.new(100, entities, solid: true), transformation: transform)
    assert_raises(RuntimeError) do
      scale_inspector(model).begin_inspection(root_group(model, [group]), [], ['solid_leaf'])
    end
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:abort]], model.events
  end

  def test_shared_solid_groups_are_made_unique_before_inspection
    model = Model.new
    old_face = Face.new(persistent_id: 10)
    shared = Definition.new(100, [old_face], solid: true)
    first = Group.new(1, 'First', shared)
    second = Group.new(2, 'Second', shared)
    root = root_group(model, [first, second])
    first_id = first.persistent_id
    second_id = second.persistent_id

    result = inspector(model).inspect(root, [], ['solid_leaf'])

    refute_same first.definition, second.definition
    assert_equal [first_id, second_id], [first.persistent_id, second.persistent_id]
    assert_equal [1, 0], [first.make_unique_count, second.make_unique_count]
    assert_equal 1, result[:prepared_unique_group_count]
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:commit]], model.events
  end

  def test_unique_non_solid_out_of_scope_and_component_targets_are_not_changed
    model = Model.new
    unique = Group.new(1, 'Unique', Definition.new(101, [Face.new(persistent_id: 11)], solid: true))
    non_solid_definition = Definition.new(102, [], solid: false)
    non_solid = Group.new(2, 'Non Solid', non_solid_definition)
    outside = Group.new(3, 'Outside', non_solid_definition)
    component_definition = Definition.new(103, [Face.new(persistent_id: 12)], solid: true)
    component = Component.new(4, 'Component', component_definition, solid: true)
    Component.new(5, 'Other Component', component_definition, solid: true)
    root = root_group(model, [unique, non_solid, component])

    result = inspector(model).inspect(root, [], ['solid_leaf'])

    assert_equal 0, result[:prepared_unique_group_count]
    assert_equal 0, unique.make_unique_count
    assert_equal 0, non_solid.make_unique_count
    assert_equal 0, outside.make_unique_count
    assert_equal 0, component.make_unique_count
    assert_empty model.events
  end

  def test_native_orientation_reads_the_post_unique_definition_without_context_entity_cache
    model = Model.new
    old_face = Face.new(persistent_id: 20)
    shared = Definition.new(200, [old_face], solid: true)
    first = Group.new(1, 'First', shared)
    second = Group.new(2, 'Second', shared)
    root = root_group(model, [first, second])
    bridge = CapturingOrientationBridge.new
    target = inspector(model, orientation_native_bridge: bridge)

    session = target.begin_inspection(root, [], ['reversed_face'])
    assert_nil bridge.load_count
    result = session.advance.fetch(:inspection)

    assert result[:passed]
    assert_equal 1, bridge.load_count
    assert_equal [first.definition.entities, second.definition.entities], bridge.entities
  end

  def test_edge_material_and_door_stages_use_fresh_post_unique_entities
    model = Model.new
    old_face = Face.new(persistent_id: 25)
    shared = Definition.new(250, [old_face], solid: true)
    first = Group.new(1, 'First', shared)
    second = Group.new(2, 'Second', shared)
    root = root_group(model, [first, second])
    edge_bridge = CapturingEdgeBridge.new
    target = SeoulSpaceVerify::ModelingInspector.new(
      orientation_native_bridge: CapturingOrientationBridge.new,
      edge_native_bridge: edge_bridge,
      model_provider: -> { model }
    )

    session = target.begin_inspection(root, [], %w[material edge])
    assert_nil edge_bridge.contexts
    session.advance
    assert_nil edge_bridge.contexts
    result = session.advance.fetch(:inspection)

    refute edge_bridge.contexts.any? { |context| context.key?(:entities) }
    assert_equal [first.definition.entities, second.definition.entities], edge_bridge.entities
    material_rule = result[:rules].find { |rule| rule[:id] == 'material' }
    material_ids = ([material_rule] + Array(material_rule[:checks])).flat_map do |container|
      Array(container[:items]).flat_map { |item| Array(item[:entity_ids]) }
    end
    current_material_ids = [first, second].flat_map do |group|
      group.definition.entities.select { |entity| entity.is_a?(Face) }.map(&:persistent_id)
    end
    assert_equal current_material_ids.sort, material_ids.map(&:to_i).uniq.sort

    door_model = Model.new
    door_old_face = Face.new(persistent_id: 26)
    door_shared = Definition.new(260, [door_old_face], solid: true)
    door_first = Group.new(11, 'First Door', door_shared)
    door_second = Group.new(12, 'Second Door', door_shared)
    door_root = root_group(door_model, [door_first, door_second], name: 'RM')
    door_inspector = CapturingDoorInspector.new
    door_target = SeoulSpaceVerify::ModelingInspector.new(
      SeoulSpaceVerify::SolidOverlapInspector.new,
      -> { Catalog.new },
      door_inspector,
      orientation_native_bridge: CapturingOrientationBridge.new,
      edge_native_bridge: CapturingEdgeBridge.new,
      model_provider: -> { door_model }
    )

    door_session = door_target.begin_inspection(door_root, [], ['door_contact'], 'rm')
    assert_nil door_inspector.contexts
    door_session.advance

    refute door_inspector.contexts.any? { |context| context.key?(:entities) }
    assert_equal [door_first.definition.entities, door_second.definition.entities], door_inspector.entities
  end

  def test_overlap_native_batch_uses_post_unique_definition_entities
    model = Model.new
    old_face = Face.new(persistent_id: 27)
    shared = Definition.new(270, [old_face], solid: true)
    first = Group.new(1, 'First', shared)
    second = Group.new(2, 'Second', shared)
    root = root_group(model, [first, second])
    overlap = CapturingOverlapInspector.new
    target = SeoulSpaceVerify::ModelingInspector.new(
      overlap,
      nil,
      CapturingDoorInspector.new,
      orientation_native_bridge: CapturingOrientationBridge.new,
      edge_native_bridge: CapturingEdgeBridge.new,
      model_provider: -> { model }
    )

    session = target.begin_inspection(root, [], ['solid_overlap'])
    assert_nil overlap.modeling_entities
    result = session.advance.fetch(:inspection)

    assert result[:passed]
    loaded_faces = overlap.modeling_entities.flatten.select { |entity| entity.is_a?(Face) }
    current_faces = [first, second].flat_map do |group|
      group.definition.entities.select { |entity| entity.is_a?(Face) }
    end
    assert_equal current_faces, loaded_faces
  end

  def test_rm_modeling_overlap_prepares_solid_groups_in_the_selected_reference_root
    model = Model.new
    rm_solid = Group.new(10, 'RM Solid', Definition.new(280, [Face.new(persistent_id: 28)], solid: true))
    rm_root = root_group(model, [rm_solid], name: 'RM')
    old_face = Face.new(persistent_id: 29)
    shared = Definition.new(290, [old_face], solid: true)
    first = Group.new(11, 'First Modeling', shared)
    second = Group.new(12, 'Second Modeling', shared)
    modeling_root = Group.new(
      901,
      'Modeling',
      Definition.new(901, [first, second], solid: false),
      model: model
    )
    overlap = CapturingOverlapInspector.new
    target = SeoulSpaceVerify::ModelingInspector.new(
      overlap,
      -> { Catalog.new },
      CapturingDoorInspector.new,
      orientation_native_bridge: CapturingOrientationBridge.new,
      edge_native_bridge: CapturingEdgeBridge.new,
      model_provider: -> { model }
    )

    session = target.begin_inspection(
      rm_root,
      [],
      ['rm_modeling_overlap'],
      'rm',
      'all',
      modeling_root,
      [],
      'subway'
    )
    assert_nil overlap.modeling_entities
    result = session.advance.fetch(:inspection)

    assert result[:passed]
    assert_equal 1, result[:prepared_unique_group_count]
    refute_same first.definition, second.definition
    assert_equal [first.definition.entities, second.definition.entities], overlap.modeling_entities
  end

  def test_solid_group_inside_shared_component_is_skipped_without_stopping_inspection
    model = Model.new
    nested = Group.new(30, 'Nested Solid', Definition.new(300, [Face.new(persistent_id: 30)], solid: true))
    component_definition = Definition.new(301, [nested], solid: false)
    first_component = Component.new(40, 'First Placement', component_definition)
    second_component = Component.new(41, 'Second Placement', component_definition)
    root = root_group(model, [first_component, second_component])

    result = inspector(model).inspect(root, [], ['solid_leaf'])

    assert result[:ok]
    assert_equal 0, result[:prepared_unique_group_count]
    assert_equal 0, nested.make_unique_count
    assert_empty model.events
  end

  def test_shared_group_ancestors_are_made_unique_before_children_are_reloaded
    model = Model.new
    nested = Group.new(30, 'Nested Solid', Definition.new(300, [Face.new(persistent_id: 30)], solid: true))
    shared_parent_definition = Definition.new(301, [nested], solid: false)
    first_parent = Group.new(40, 'First Group Placement', shared_parent_definition)
    second_parent = Group.new(41, 'Second Group Placement', shared_parent_definition)
    root = root_group(model, [first_parent, second_parent])

    result = inspector(model).inspect(root, [], ['solid_leaf'])
    first_nested = first_parent.entities.first
    second_nested = second_parent.entities.first

    assert result[:ok]
    assert_equal 1, result[:prepared_unique_ancestor_group_count]
    assert_equal 1, result[:prepared_unique_group_count]
    refute_same first_parent.definition, second_parent.definition
    refute_same first_nested, second_nested
    refute_same first_nested.definition, second_nested.definition
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:commit]], model.events
  end

  def test_make_unique_failure_aborts_and_prevents_native_loading
    model = Model.new
    shared = Definition.new(400, [Face.new(persistent_id: 40)], solid: true)
    Group.new(1, 'Failing', shared, fail_unique: true)
    Group.new(2, 'Second', shared)
    root = root_group(model, shared.instances.dup)
    bridge = CapturingOrientationBridge.new

    error = assert_raises(RuntimeError) do
      inspector(model, orientation_native_bridge: bridge).begin_inspection(root, [], ['reversed_face'])
    end

    assert_equal 'make_unique failed', error.message
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:abort]], model.events
    assert_nil bridge.load_count
  end

  def test_rm_inspection_uses_the_same_unique_preparation_policy
    model = Model.new
    shared = Definition.new(500, [Face.new(persistent_id: 50)], solid: true)
    first = Group.new(1, 'First RM', shared)
    second = Group.new(2, 'Second RM', shared)
    root = root_group(model, [first, second], name: 'RM')

    result = inspector(model).inspect(root, [], ['solid_leaf'], 'rm')

    assert_equal 1, result[:prepared_unique_group_count]
    refute_same first.definition, second.definition
  end

  def test_locked_ancestor_is_reported_as_a_preparation_error
    model = Model.new
    shared = Definition.new(600, [Face.new(persistent_id: 60)], solid: true)
    first = Group.new(1, 'First', shared)
    Group.new(2, 'Second', shared)
    locked_parent = Group.new(3, 'Locked Parent', Definition.new(601, [first], solid: false), locked: true)
    root = root_group(model, [locked_parent])

    error = assert_raises(RuntimeError) { inspector(model).begin_inspection(root, [], ['solid_leaf']) }

    assert_includes error.message, '잠긴 Group 또는 조상'
    assert_equal [[:start, 'Prepare Unique Inspection Solid Groups', true], [:abort]], model.events
  end

  def test_preflight_without_required_changes_is_read_only
    model = Model.new
    solid = Group.new(1, 'Unique Solid', Definition.new(101, [Face.new(persistent_id: 11)], solid: true))
    component_definition = Definition.new(102, [Face.new(persistent_id: 12)], solid: true)
    component = Component.new(2, 'Component', component_definition, solid: true)
    Component.new(3, 'Other Component', component_definition, solid: true)
    root = root_group(model, [solid, component])

    result = inspector(model).preflight_inspection_preparation([[root, []]])

    refute result[:required]
    refute result[:requires_unique]
    refute result[:requires_normalization]
    assert_equal 0, result[:candidate_group_count]
    assert_empty result[:candidate_groups]
    assert result[:counts_exact]
    assert_equal 0, solid.make_unique_count
    assert_equal 0, component.make_unique_count
    assert_empty model.events
  end

  def test_preflight_reports_shared_solid_candidates_without_making_unique
    model = Model.new
    shared = Definition.new(200, [Face.new(persistent_id: 20)], solid: true)
    first = Group.new(1, 'First', shared)
    second = Group.new(2, 'Second', shared)
    root = root_group(model, [first, second])
    target = inspector(model)

    result = target.preflight_inspection_preparation([[root, []]])

    assert result[:required]
    assert result[:requires_unique]
    refute result[:requires_normalization]
    assert_equal 2, result[:candidate_group_count]
    refute result[:counts_exact] # One make_unique can remove the need for another.
    assert_equal ['Modeling / First', 'Modeling / Second'], result[:candidate_groups].map { |item| item[:path] }
    assert_equal %w[900.1 900.2], result[:candidate_groups].map { |item| item[:persistent_id_path] }
    assert result[:candidate_groups].all? { |item| item[:requires_unique] && item[:solid] }
    assert_same shared, first.definition
    assert_same shared, second.definition
    assert_equal [0, 0], [first.make_unique_count, second.make_unique_count]
    assert_empty model.events
  end

  def test_preflight_shared_ancestor_marks_counts_as_non_exact
    model = Model.new
    nested = Group.new(3, 'Nested Solid', Definition.new(303, [Face.new(persistent_id: 33)], solid: true))
    shared_parent = Definition.new(301, [nested], solid: false)
    first = Group.new(4, 'First Parent', shared_parent)
    second = Group.new(5, 'Second Parent', shared_parent)
    root = root_group(model, [first, second])

    result = inspector(model).preflight_inspection_preparation([[root, []]])

    assert result[:requires_unique]
    refute result[:counts_exact]
    assert result[:candidate_groups].any? { |item| item[:path] == 'Modeling / First Parent' && !item[:solid] }
    assert_same shared_parent, first.definition
    assert_same shared_parent, second.definition
    assert_equal [0, 0], [first.make_unique_count, second.make_unique_count]
    assert_empty model.events
  end

  def test_preflight_detects_scale_shear_and_reflection_without_geometry_bake
    transforms = [
      [[2, 0, 0], [0, 0.5, 0], [0, 0, 1]],
      [[1, 0, 0], [0.25, 1, 0], [0, 0, 1]],
      [[-1, 0, 0], [0, 1, 0], [0, 0, 1]]
    ]
    transforms.each_with_index do |axes, index|
      model = Model.new
      face = GeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])
      transformation = GeometryTransformation.new(axes)
      group = GeometryGroup.new(index + 1, "Scaled #{index}", Definition.new(500 + index,
        GeometryEntities.new([face]), solid: true), transformation: transformation)
      root = root_group(model, [group])
      positions = face.vertices.map { |vertex| vertex.position.to_a }

      result = scale_inspector(model).preflight_inspection_preparation([[root, []]])

      assert result[:required]
      assert result[:requires_normalization]
      refute result[:requires_unique]
      assert result[:counts_exact]
      assert_equal 1, result[:candidate_group_count]
      assert result[:candidate_groups].first[:requires_normalization]
      assert_same transformation, group.transformation
      assert_equal positions, face.vertices.map { |vertex| vertex.position.to_a }
      assert_equal 0, group.make_unique_count
      assert_empty model.events
    end
  end

  def test_preflight_uses_both_requested_roots_and_excludes_component_ancestors
    model = Model.new
    rm_shared = Definition.new(601, [Face.new(persistent_id: 61)], solid: true)
    rm_first = Group.new(1, 'RM First', rm_shared)
    rm_second = Group.new(2, 'RM Second', rm_shared)
    rm_root = root_group(model, [rm_first, rm_second], name: 'RM')

    modeling_shared = Definition.new(602, [Face.new(persistent_id: 62)], solid: true)
    modeling_first = Group.new(3, 'Modeling First', modeling_shared)
    modeling_second = Group.new(4, 'Modeling Second', modeling_shared)
    modeling_root = Group.new(901, 'Modeling', Definition.new(901,
      [modeling_first, modeling_second], solid: false), model: model)
    component = Component.new(10, 'Component Ancestor', Definition.new(603, [], solid: false))

    result = inspector(model).preflight_inspection_preparation([
      [rm_root, []],
      [modeling_root, []],
      [rm_first, [component]]
    ])

    assert result[:required]
    assert_equal 4, result[:candidate_group_count]
    assert_equal ['RM / RM First', 'RM / RM Second', 'Modeling / Modeling First',
                  'Modeling / Modeling Second'], result[:candidate_groups].map { |item| item[:path] }
    assert_equal [0, 0, 0, 0], [rm_first, rm_second, modeling_first, modeling_second].map(&:make_unique_count)
    assert_empty model.events
  end

  def test_preflight_deduplicates_identical_roots_for_scale_normalization_count
    model = Model.new
    face = GeometryFace.new([[0, 0, 0], [1, 0, 0], [0, 1, 0]])
    transform = GeometryTransformation.new([[2, 0, 0], [0, 1, 0], [0, 0, 1]])
    scaled = GeometryGroup.new(
      10, 'Scaled', Definition.new(110, GeometryEntities.new([face]), solid: true),
      transformation: transform
    )
    root = root_group(model, [scaled], name: 'Shared Selection')
    before = face.vertices.map { |vertex| vertex.position.to_a }

    result = scale_inspector(model).preflight_inspection_preparation([[root, []], [root, []]])

    assert result[:required]
    assert result[:requires_normalization]
    refute result[:requires_unique]
    assert result[:counts_exact]
    assert_equal 1, result[:candidate_group_count]
    assert_equal ['Shared Selection / Scaled'], result[:candidate_groups].map { |item| item[:path] }
    assert_equal ['900.10'], result[:candidate_groups].map { |item| item[:persistent_id_path] }
    assert_same transform, scaled.transformation
    assert_equal before, face.vertices.map { |vertex| vertex.position.to_a }
    assert_empty model.events
  end

  private

  def scale_inspector(model)
    target = inspector(model)
    target.define_singleton_method(:normalized_solid_transformation) do |old, x, y, z|
      GeometryTransformation.new([x, y, z], old.origin.to_a)
    end
    target
  end

  def root_group(model, children, name: 'Modeling')
    Group.new(900, name, Definition.new(900, children, solid: false), model: model)
  end

  def inspector(model, orientation_native_bridge: CapturingOrientationBridge.new)
    SeoulSpaceVerify::ModelingInspector.new(
      orientation_native_bridge: orientation_native_bridge,
      model_provider: -> { model }
    )
  end
end
