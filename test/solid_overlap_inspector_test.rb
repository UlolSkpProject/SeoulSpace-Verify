# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/inspectors/solid_overlap_inspector'

class SolidOverlapInspectorTest < Minitest::Test
  class FakeVerifier
    attr_reader :calls

    def initialize(result)
      @result = result
      @calls = []
    end

    def begin_session(contexts, target_entities)
      @calls << [:begin, contexts, target_entities]
      true
    end

    def inspect_pair(first, second, target_entities, parent_transformation = nil)
      @calls << [:inspect, first, second, target_entities, parent_transformation]
      @result
    end

    def end_session
      @calls << [:end]
      true
    end
  end

  class FakeNativeBridge
    attr_reader :calls
    attr_accessor :overlap_result

    def initialize
      @calls = []
      @progress = { current: 0, total: 0, running: false, completed: true, overlap_keys: [] }
      @overlap_result = [0.25, 'vertices', 'triangles', false]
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

    def start_check(type, thin_threshold_inches, direct_overlap_threshold_inches)
      @calls << [:check, type, thin_threshold_inches, direct_overlap_threshold_inches]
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
      @overlap_result
    end

    def overlay_geometry(vertex_buffer, triangle_buffer)
      { vertices: vertex_buffer, triangles: triangle_buffer }
    end
  end

  def setup
    @bridge = FakeNativeBridge.new
    @inspector = SeoulSpaceVerify::SolidOverlapInspector.new(@bridge)
  end

  def test_load_session_replaces_pools_without_clearing_full_native_session
    modeling = [solid_context('m1')]
    rm = [solid_context('r1'), solid_context('r2')]

    counts = @inspector.load_session(modeling_contexts: modeling, rm_contexts: rm)

    assert_equal({ modeling: 1, rm: 2 }, counts)
    assert_equal [:load_modeling, :load_rm], @bridge.calls.map(&:first)
  end

  def test_check_progress_release_and_lazy_geometry_delegate_to_native
    @inspector.start_check('modeling_rm', 0.05, 0.1)
    assert @inspector.progress[:completed]
    assert @inspector.release_solid_pools
    geometry = @inspector.overlap_geometry('modeling_rm', '10.1:20.1')

    assert_equal({ vertices: 'vertices', triangles: 'triangles' }, geometry)
    assert_includes @bridge.calls, [:check, 'modeling_rm', 0.05, 0.1]
    assert_includes @bridge.calls, [:get_overlap, 'modeling_rm', '10.1:20.1']
  end

  def test_overlap_record_keeps_volume_and_geometry_from_the_same_native_result
    record = @inspector.overlap_record('modeling_rm', '10.1:20.1')

    assert_equal 0.25, record[:volume]
    assert_equal({ vertices: 'vertices', triangles: 'triangles' }, record[:geometry])
    refute record[:direct_overlap]
    assert_equal [[:get_overlap, 'modeling_rm', '10.1:20.1']], @bridge.calls
  end

  def test_direct_native_overlap_skips_sketchup_boolean
    verifier = FakeVerifier.new(
      ok: true,
      overlap: false,
      volume_in3: 0.0,
      volume_mm3: 0.0,
      overlay_geometry: nil
    )
    @bridge.overlap_result = [0.25, 'vertices', 'triangles', true]
    inspector = SeoulSpaceVerify::SolidOverlapInspector.new(@bridge, sketchup_verifier: verifier)
    first = solid_context('10.1')
    second = solid_context('20.1')
    target_entities = Object.new

    inspector.begin_verification_session([first, second], target_entities)
    result = inspector.verify_candidate('modeling', '10.1:20.1', first, second, target_entities)
    inspector.end_verification_session

    assert result[:ok]
    assert result[:overlap]
    assert result[:direct_overlap]
    assert_equal 0.25, result[:native_volume]
    assert_equal 0.25, result[:volume]
    assert_equal({ vertices: 'vertices', triangles: 'triangles' }, result[:geometry])
    refute_includes verifier.calls.map(&:first), :inspect
  end

  def test_native_positive_candidate_is_rejected_when_sketchup_boolean_has_no_volume
    verifier = FakeVerifier.new(
      ok: true,
      overlap: false,
      volume_in3: 0.0,
      volume_mm3: 0.0,
      overlay_geometry: nil
    )
    inspector = SeoulSpaceVerify::SolidOverlapInspector.new(@bridge, sketchup_verifier: verifier)
    first = solid_context('10.1')
    second = solid_context('20.1')
    target_entities = Object.new

    inspector.begin_verification_session([first, second], target_entities)
    result = inspector.verify_candidate('modeling', '10.1:20.1', first, second, target_entities)
    inspector.end_verification_session

    assert result[:ok]
    refute result[:overlap]
    assert_equal 0.25, result[:native_volume]
    assert_equal 0.0, result[:sketchup_volume]
    assert_nil result[:geometry]
    assert_equal %i[begin inspect end], verifier.calls.map(&:first)
  end

  def test_native_positive_candidate_falls_back_to_native_geometry_when_sketchup_geometry_is_missing
    verifier = FakeVerifier.new(
      ok: true,
      overlap: true,
      volume_in3: 2.0,
      volume_mm3: 2.0 * (25.4**3),
      overlay_geometry: nil
    )
    inspector = SeoulSpaceVerify::SolidOverlapInspector.new(@bridge, sketchup_verifier: verifier)
    first = solid_context('10.1')
    second = solid_context('20.1')
    target_entities = Object.new

    result = inspector.verify_candidate('modeling', '10.1:20.1', first, second, target_entities)

    assert result[:overlap]
    assert_equal({ vertices: 'vertices', triangles: 'triangles' }, result[:geometry])
    assert_equal 2.0 * SeoulSpaceVerify::SolidOverlapInspector::CUBIC_INCH_TO_CUBIC_METER,
                 result[:sketchup_volume]
    assert_equal result[:sketchup_volume], result[:volume]
  end

  def test_native_positive_candidate_keeps_sketchup_boolean_geometry_and_volume
    geometry = { triangles: [:sketchup_triangle], lines: [] }
    verifier = FakeVerifier.new(
      ok: true,
      overlap: true,
      volume_in3: 2.0,
      volume_mm3: 2.0 * (25.4**3),
      overlay_geometry: geometry
    )
    inspector = SeoulSpaceVerify::SolidOverlapInspector.new(@bridge, sketchup_verifier: verifier)
    first = solid_context('10.1')
    second = solid_context('20.1')
    target_entities = Object.new

    inspector.begin_verification_session([first, second], target_entities)
    result = inspector.verify_candidate('rm', '10.1:20.1', first, second, target_entities)
    inspector.end_verification_session

    assert result[:overlap]
    assert_equal geometry, result[:geometry]
    assert_equal 2.0 * SeoulSpaceVerify::SolidOverlapInspector::CUBIC_INCH_TO_CUBIC_METER,
                 result[:sketchup_volume]
    assert_equal result[:sketchup_volume], result[:volume]
    assert_equal 'rm', result[:native_type]
  end

  private

  def solid_context(id)
    { leaf: true, solid: true, persistent_id_path: id.to_s }
  end
end
