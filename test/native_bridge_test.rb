# frozen_string_literal: true

require 'minitest/autorun'

module Sketchup
  class Face; end
end

require_relative '../seoul_space_verify/bridges/native_bridge'

class NativeBridgeTest < Minitest::Test
  Point = Struct.new(:x, :y, :z)
  Transform = Struct.new(:values) do
    def to_a
      values
    end
  end

  class Mesh
    attr_reader :points, :polygons

    def initialize
      @points = [Point.new(0, 0, 0), Point.new(1, 0, 0), Point.new(0, 1, 0)]
      @polygons = [[1, 2, 3]]
    end

    def count_points
      points.length
    end
  end

  class Face < Sketchup::Face
    def mesh(_flags)
      Mesh.new
    end
  end

  Definition = Struct.new(:entities)
  Group = Struct.new(:definition) do
    def entities
      definition.entities
    end
  end

  def test_solid_batch_uses_the_documented_little_endian_aligned_format
    key = '10.21.123'
    identity = [
      1, 0, 0, 0,
      0, 1, 0, 0,
      0, 0, 1, 0,
      0, 0, 0, 1
    ]
    context = {
      leaf: true,
      solid: true,
      persistent_id_path: key,
      transformation: Transform.new(identity),
      group: Group.new(Definition.new([Face.new]))
    }

    batch = SeoulSpaceVerify::NativeBridge.solid_batch([context])
    solid_count, record_size, key_length, vertex_count, triangle_count = batch.unpack('Q<5')
    padded_key_size = (key.bytesize + 7) & ~7

    assert_equal 1, solid_count
    assert_equal key.bytesize, key_length
    assert_equal 3, vertex_count
    assert_equal 1, triangle_count
    assert_equal 32 + padded_key_size + 128 + 72 + 24, record_size
    assert_equal 8 + record_size, batch.bytesize
    assert_equal key, batch.byteslice(40, key.bytesize)
    assert_equal "\0" * (padded_key_size - key.bytesize), batch.byteslice(40 + key.bytesize, padded_key_size - key.bytesize)

    transform_offset = 40 + padded_key_size
    assert_equal identity.map(&:to_f), batch.byteslice(transform_offset, 128).unpack('E16')
    vertex_offset = transform_offset + 128
    assert_equal [0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0],
                 batch.byteslice(vertex_offset, 72).unpack('E9')
    assert_equal [0, 1, 2], batch.byteslice(vertex_offset + 72, 24).unpack('Q<3')
  end

  def test_pair_key_sorts_paths_as_strings
    assert_equal '10:2', SeoulSpaceVerify::NativeBridge.pair_key(%w[2 10])
  end
end
