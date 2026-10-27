# frozen_string_literal: true
# encoding: UTF-8

require_relative '../bridges/native_bridge'
require_relative 'sketchup_solid_overlap_verifier'

module SeoulSpaceVerify
  class SolidOverlapInspector
    CUBIC_INCH_TO_CUBIC_METER = 0.000016387064

    attr_reader :rejected_contexts_by_pool

    def initialize(native_bridge = NativeBridge, sketchup_verifier: SketchupSolidOverlapVerifier.new)
      @native_bridge = native_bridge
      @sketchup_verifier = sketchup_verifier
      @rejected_contexts_by_pool = { modeling: [], rm: [] }
    end

    def load_session(modeling_contexts:, rm_contexts:)
      @rejected_contexts_by_pool = { modeling: [], rm: [] }
      modeling_count = load_solid_pool(:modeling, solid_contexts(modeling_contexts))
      rm_count = load_solid_pool(:rm, solid_contexts(rm_contexts))
      { modeling: modeling_count, rm: rm_count }
    rescue LoadError, StandardError
      clear_session
      raise
    end

    def start_check(type, thin_threshold_inches, direct_overlap_threshold_inches)
      overlap_tolerance = Float(thin_threshold_inches)
      result = @native_bridge.start_check(type, overlap_tolerance, direct_overlap_threshold_inches)
      @overlap_tolerance_inches = overlap_tolerance
      result
    end

    def progress
      @native_bridge.get_progress
    end

    def release_solid_pools
      @native_bridge.release_solid_pools
    end

    def overlap_record(type, pair_key)
      result = @native_bridge.get_overlap(type, pair_key)
      return nil unless result

      volume, vertex_buffer, triangle_buffer, direct_overlap = result
      {
        volume: volume.to_f,
        geometry: @native_bridge.overlay_geometry(vertex_buffer, triangle_buffer),
        direct_overlap: direct_overlap == true
      }
    end

    def overlap_geometry(type, pair_key)
      overlap_record(type, pair_key)&.fetch(:geometry)
    end

    def begin_verification_session(contexts, target_entities)
      @sketchup_verifier.begin_session(solid_contexts(contexts), target_entities)
    end

    def verify_candidate(type, pair_key, first, second, target_entities, overlay_parent_transformation = nil)
      native_result = @native_bridge.get_overlap(type, pair_key)
      return verification_failure("Native overlap result is missing for #{pair_key}.") unless native_result

      native_volume, vertex_buffer, triangle_buffer, direct_overlap = native_result
      native_volume = native_volume.to_f
      if direct_overlap == true
        return {
          ok: true,
          overlap: true,
          native_volume: native_volume,
          volume: native_volume,
          geometry: @native_bridge.overlay_geometry(vertex_buffer, triangle_buffer),
          native_type: type,
          pair_key: pair_key,
          direct_overlap: true
        }
      end

      result = @sketchup_verifier.inspect_pair(
        first,
        second,
        target_entities,
        overlay_parent_transformation,
        overlap_tolerance_inches: @overlap_tolerance_inches
      )
      return result.merge(native_volume: native_volume, native_type: type, pair_key: pair_key) unless result[:ok]

      sketchup_volume = result[:volume_in3].to_f * CUBIC_INCH_TO_CUBIC_METER
      geometry = result[:overlay_geometry]
      if result[:overlap] && !geometry
        begin
          geometry = @native_bridge.overlay_geometry(vertex_buffer, triangle_buffer)
        rescue StandardError => e
          puts '[SeoulSpace Verify] Overlap Geometry Warning'
          puts "Pair: #{pair_key}"
          puts "Message: Native fallback geometry를 만들 수 없습니다: #{e.message}"
        end
      end
      result.merge(
        native_volume: native_volume,
        sketchup_volume: sketchup_volume,
        volume: sketchup_volume,
        geometry: geometry,
        native_type: type,
        pair_key: pair_key,
        direct_overlap: false
      )
    end

    def end_verification_session
      @sketchup_verifier.end_session
    end

    def clear_session
      begin
        @sketchup_verifier.end_session
      rescue StandardError
        nil
      end
      @native_bridge.clear_session
    end

    private

    def load_solid_pool(pool, contexts)
      method = pool == :modeling ? :load_modeling_batch : :load_rm_batch
      loaded = @native_bridge.public_send(method, contexts).to_i
      return loaded if loaded == contexts.length

      validate_loaded_count!(loaded, contexts.length)
      rejected = rejected_solid_contexts(contexts, method, loaded)
      rejected_ids = rejected.each_with_object({}) { |context, ids| ids[context.object_id] = true }
      accepted = contexts.reject { |context| rejected_ids[context.object_id] }
      accepted_count = @native_bridge.public_send(method, accepted).to_i
      raise 'Native overlap pool reload count is inconsistent.' unless accepted_count == accepted.length

      @rejected_contexts_by_pool[pool] = rejected
      accepted_count
    end

    # Diagnose only mismatched batches. A rejected Solid is independent of
    # other Solids during Native pool loading; halve only failing subsets.
    def rejected_solid_contexts(contexts, method, accepted_count)
      validate_loaded_count!(accepted_count, contexts.length)
      return [] if accepted_count == contexts.length
      return contexts if accepted_count.zero? || contexts.length == 1

      middle = contexts.length / 2
      first = contexts[0...middle]
      second = contexts[middle..]
      first_count = @native_bridge.public_send(method, first).to_i
      validate_loaded_count!(first_count, first.length)
      second_count = accepted_count - first_count
      validate_loaded_count!(second_count, second.length)
      rejected_solid_contexts(first, method, first_count) +
        rejected_solid_contexts(second, method, second_count)
    end

    def validate_loaded_count!(count, size)
      raise 'Native overlap solid count is inconsistent.' unless count.between?(0, size)
    end

    def solid_contexts(contexts)
      Array(contexts).select { |context| context[:leaf] && context[:solid] }
    end

    def verification_failure(message)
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
