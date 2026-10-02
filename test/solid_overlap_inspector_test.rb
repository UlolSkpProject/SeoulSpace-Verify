# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/inspectors/solid_overlap_inspector'

class SolidOverlapInspectorTest < Minitest::Test
  class FakeNativeBridge
    attr_reader :calls

    def initialize
      @calls = []
      @progress = { current: 0, total: 0, running: false, completed: true, overlap_keys: [] }
    end

    def clear_session
      @calls << [:clear]
      true
    end

    def load_modeling_batch(contexts)
      @calls << [:load_modeling, contexts]
      contexts.length
    end

    def load_rm_batch(contexts)
      @calls << [:load_rm, contexts]
      contexts.length
    end

    def start_check(type)
      @calls << [:check, type]
      true
    end

    def get_progress
      @progress
    end

    def release_solid_pools
      @calls << [:release]
      true
    end

    def get_overlap(type, pair_key)
      @calls << [:get_overlap, type, pair_key]
      [0.25, 'vertices', 'triangles']
    end

    def overlay_geometry(vertex_buffer, triangle_buffer)
      { vertices: vertex_buffer, triangles: triangle_buffer }
    end
  end

  def setup
    @bridge = FakeNativeBridge.new
    @inspector = SeoulSpaceVerify::SolidOverlapInspector.new(@bridge)
  end

  def test_candidate_pairs_include_every_possible_pair_without_broad_phase
    contexts = 4.times.map { |index| solid_context(index) }

    pairs = @inspector.candidate_pairs(contexts)

    assert_equal 6, pairs.length
    assert_equal contexts.combination(2).to_a, pairs
  end

  def test_cross_pairs_are_the_complete_cartesian_product
    modeling = 3.times.map { |index| solid_context("m#{index}") }
    rm = 2.times.map { |index| solid_context("r#{index}") }

    assert_equal modeling.product(rm), @inspector.candidate_cross_pairs(modeling, rm)
  end

  def test_load_session_clears_then_loads_one_batch_per_pool
    modeling = [solid_context('m1')]
    rm = [solid_context('r1'), solid_context('r2')]

    counts = @inspector.load_session(modeling_contexts: modeling, rm_contexts: rm)

    assert_equal({ modeling: 1, rm: 2 }, counts)
    assert_equal [:clear, :load_modeling, :load_rm], @bridge.calls.map(&:first)
  end

  def test_check_progress_release_and_lazy_geometry_delegate_to_native
    @inspector.start_check('modeling_rm')
    assert @inspector.progress[:completed]
    assert @inspector.release_solid_pools
    geometry = @inspector.overlap_geometry('modeling_rm', '10.1:20.1')

    assert_equal({ vertices: 'vertices', triangles: 'triangles' }, geometry)
    assert_includes @bridge.calls, [:check, 'modeling_rm']
    assert_includes @bridge.calls, [:get_overlap, 'modeling_rm', '10.1:20.1']
  end

  private

  def solid_context(id)
    { leaf: true, solid: true, persistent_id_path: id.to_s }
  end
end
