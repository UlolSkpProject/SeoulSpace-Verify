# frozen_string_literal: true

require 'minitest/autorun'

class NativeExtensionNamingTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  EXTENSIONS = {
    adjacency: 'rm_door_adjacency_inspector',
    edge: 'edge_classification_inspector',
    orientation: 'face_orientation_inspector',
    overlap: 'solid_overlap_inspector'
  }.freeze

  def test_cmake_output_bridge_path_and_ruby_init_symbol_share_the_same_basename
    EXTENSIONS.each do |directory, basename|
      cmake = read("seoul_space_verify/native/#{directory}/CMakeLists.txt")
      entry = read("seoul_space_verify/native/#{directory}/src/native_entry.cpp")
      bridge = read(bridge_path(directory))

      assert_includes cmake, %(OUTPUT_NAME "#{basename}")
      assert_includes entry, "void Init_#{basename}()"
      assert_includes bridge, "#{basename}.so"
    end
  end

  private

  def bridge_path(directory)
    case directory
    when :adjacency then 'seoul_space_verify/bridges/adjacency_native_bridge.rb'
    when :edge then 'seoul_space_verify/bridges/edge_native_bridge.rb'
    when :orientation then 'seoul_space_verify/bridges/orientation_native_bridge.rb'
    else 'seoul_space_verify/bridges/native_bridge.rb'
    end
  end

  def read(relative_path)
    File.read(File.join(ROOT, relative_path), encoding: 'UTF-8')
  end
end
