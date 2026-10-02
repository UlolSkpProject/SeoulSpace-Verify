# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/inspectors/modeling_edge_inspector'

class ModelingEdgeInspectorTest < Minitest::Test
  Point = Struct.new(:x, :y, :z)
  Vertex = Struct.new(:position)
  Loop = Struct.new(:vertices)
  Texture = Struct.new(:width, :height)
  class Material
    attr_reader :texture

    def initialize(texture = nil)
      @texture = texture
    end
  end

  class UVHelper
    def initialize(mapping)
      @mapping = mapping
    end

    def get_front_UVQ(point)
      u, v = @mapping.call(point)
      Point.new(u, v, 1.0)
    end
  end

  class Face
    attr_reader :material, :outer_loop

    def initialize(material:, mapping: nil, coplanar: true)
      @material = material
      @mapping = mapping || ->(point) { [point.x, point.y] }
      @coplanar = coplanar
      @outer_loop = Loop.new([
        Vertex.new(Point.new(0.0, 0.0, 0.0)),
        Vertex.new(Point.new(2.0, 0.0, 0.0)),
        Vertex.new(Point.new(0.0, 3.0, 0.0))
      ])
    end

    def coplanar_with?(_other)
      @coplanar
    end

    def get_UVHelper(_front, _back, *_writer)
      UVHelper.new(@mapping)
    end
  end

  Edge = Struct.new(:faces, :softened, :smooth, :material, keyword_init: true) do
    def soft?
      softened == true
    end

    def smooth?
      smooth == true
    end
  end

  def setup
    @inspector = SeoulSpaceVerify::ModelingEdgeInspector.new
  end

  def test_one_face_edge_is_not_a_candidate
    edge = edge_with([face(material: nil)], soft: true)

    assert_nil @inspector.classification(edge, nil)
  end

  def test_two_non_coplanar_faces_are_not_a_candidate
    faces = [face(material: nil, coplanar: false), face(material: nil)]

    assert_nil @inspector.classification(edge_with(faces, soft: true), nil)
  end

  def test_different_material_without_soft_is_normal
    edge = edge_with([face(material: Material.new), face(material: Material.new)], soft: false)

    assert_nil @inspector.classification(edge, nil)
  end

  def test_different_material_with_soft_is_soft_edge
    edge = edge_with([face(material: Material.new), face(material: Material.new)], soft: true)

    assert_equal :soft_edge, @inspector.classification(edge, nil)
  end

  def test_same_untextured_effective_material_is_unnecessary_regardless_of_soft
    inherited = Material.new
    faces = [face(material: nil), face(material: nil)]

    assert_equal :unnecessary_edge, @inspector.classification(edge_with(faces, soft: false), inherited)
    assert_equal :unnecessary_edge, @inspector.classification(edge_with(faces, soft: true), inherited)
  end

  def test_uv_direction_difference_is_not_equivalent
    first = textured_face { |point| [point.x, point.y] }
    second = textured_face(first.material) { |point| [point.y, -point.x] }

    refute @inspector.equivalent_texture_mapping?(first, second, first.material)
  end

  def test_uv_scale_difference_is_not_equivalent
    first = textured_face { |point| [point.x, point.y] }
    second = textured_face(first.material) { |point| [point.x * 2.0, point.y] }

    refute @inspector.equivalent_texture_mapping?(first, second, first.material)
  end

  def test_uv_mirror_or_flip_difference_is_not_equivalent
    first = textured_face { |point| [point.x, point.y] }
    mirrored = textured_face(first.material) { |point| [-point.x, point.y] }
    flipped = textured_face(first.material) { |point| [point.x, -point.y] }

    refute @inspector.equivalent_texture_mapping?(first, mirrored, first.material)
    refute @inspector.equivalent_texture_mapping?(first, flipped, first.material)
  end

  def test_non_integer_tile_offset_is_not_equivalent
    first = textured_face { |point| [point.x, point.y] }
    second = textured_face(first.material) { |point| [point.x + 0.25, point.y] }

    refute @inspector.equivalent_texture_mapping?(first, second, first.material)
  end

  def test_positive_one_tile_offset_is_equivalent
    first = textured_face { |point| [point.x, point.y] }
    second = textured_face(first.material) { |point| [point.x + 1.0, point.y + 2.0] }

    assert @inspector.equivalent_texture_mapping?(first, second, first.material)
  end

  def test_negative_integer_tile_offset_is_equivalent
    first = textured_face { |point| [point.x, point.y] }
    second = textured_face(first.material) { |point| [point.x - 3.0, point.y - 2.0] }

    assert @inspector.equivalent_texture_mapping?(first, second, first.material)
  end

  def test_integer_tile_offset_with_floating_point_noise_is_equivalent
    first = textured_face { |point| [point.x, point.y] }
    second = textured_face(first.material) do |point|
      [point.x + 1.000_001, point.y - 1.999_999]
    end

    assert @inspector.equivalent_texture_mapping?(first, second, first.material)
  end

  private

  def face(material:, mapping: nil, coplanar: true)
    Face.new(material: material, mapping: mapping, coplanar: coplanar)
  end

  def textured_face(material = Material.new(Texture.new(100.0, 200.0)), &mapping)
    face(material: material, mapping: mapping)
  end

  def edge_with(faces, soft:)
    Edge.new(faces: faces, softened: soft, smooth: true)
  end
end
