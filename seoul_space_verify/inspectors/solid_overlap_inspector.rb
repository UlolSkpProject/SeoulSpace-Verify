# frozen_string_literal: true
# encoding: UTF-8

require_relative '../bridges/native_bridge'

module SeoulSpaceVerify
  class SolidOverlapInspector
    def initialize(native_bridge = NativeBridge)
      @native_bridge = native_bridge
    end

    def candidate_pairs(contexts)
      solids = solid_contexts(contexts)
      solids.each_with_index.flat_map do |first, index|
        solids.drop(index + 1).map { |second| [first, second] }
      end
    end

    def candidate_cross_pairs(first_contexts, second_contexts)
      solid_contexts(first_contexts).product(solid_contexts(second_contexts))
    end

    def load_session(modeling_contexts:, rm_contexts:)
      clear_session
      modeling_count = @native_bridge.load_modeling_batch(solid_contexts(modeling_contexts))
      rm_count = @native_bridge.load_rm_batch(solid_contexts(rm_contexts))
      { modeling: modeling_count, rm: rm_count }
    rescue LoadError, StandardError
      clear_session
      raise
    end

    def start_check(type)
      @native_bridge.start_check(type)
    end

    def progress
      @native_bridge.get_progress
    end

    def release_solid_pools
      @native_bridge.release_solid_pools
    end

    def overlap_geometry(type, pair_key)
      result = @native_bridge.get_overlap(type, pair_key)
      return nil unless result

      _volume, vertex_buffer, triangle_buffer = result
      @native_bridge.overlay_geometry(vertex_buffer, triangle_buffer)
    end

    def clear_session
      @native_bridge.clear_session
    end

    private

    def solid_contexts(contexts)
      Array(contexts).select { |context| context[:leaf] && context[:solid] }
    end
  end
end
