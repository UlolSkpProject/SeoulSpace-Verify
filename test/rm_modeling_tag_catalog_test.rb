# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'json'
require_relative '../seoul_space_verify/domain/rm_modeling_tag_catalog'

class RmModelingTagCatalogTest < Minitest::Test
  Catalog = SeoulSpaceVerify::RmModelingTagCatalog

  def test_catalog_classifies_rm_kinds_and_building_specific_obstacles
    catalog = Catalog.new([
      row('구조', 'RM', 'DR', '문(공간)'),
      row('구조', 'RM', 'WD', '창문(공간)'),
      row('지하철', 'IP', 'RM_05', '계단(공간)'),
      row('공공시설건물', 'ET', 'RM_01', '기타 공간'),
      row('지하철', 'MV', 'FC_02', '계단'),
      row('공공시설건물', 'MV', 'FC_01', '계단'),
      row('구조', 'IS', 'WL', '벽'),
      row('구조', 'IS', 'DR', '문'),
      row('구조', 'IS', 'WD', '창문')
    ])

    assert_equal :door, catalog.rm_kind('F01F01_RM_DR', building_type: '지하철')
    assert_equal :window, catalog.rm_kind('F01F01_RM_WD', building_type: '공공기관')
    assert_equal :stair, catalog.rm_kind('B01F01_IP_RM_05', building_type: 'subway')
    assert_nil catalog.modeling_kind('B01F01_IP_RM_05', building_type: 'subway')
    assert_equal :other, catalog.rm_kind('F01F01_ET_RM_01', building_type: '공공시설건물')
    assert_equal :structure, catalog.modeling_kind('F01F01_IS_WL', building_type: 'public')
    assert_equal :door, catalog.modeling_kind('F01F01_IS_DR', building_type: 'subway')
    assert_equal :window, catalog.modeling_kind('F01F01_IS_WD', building_type: 'public')
    assert_equal :movement, catalog.modeling_kind('F01F01_MV_FC_02', building_type: 'subway')
    assert_nil catalog.modeling_kind('F01F01_MV_FC_02', building_type: 'public')
    assert_equal :movement, catalog.modeling_kind('F01F01_MV_FC_01', building_type: '공공기관')
  end

  def test_only_exact_other_space_category_is_included
    catalog = Catalog.new([
      row('지하철', 'ET', 'RM_01', '기타공간(진입불가 구역)'),
      row('지하철', 'IP', 'RM_23', '기타공간')
    ])

    assert_nil catalog.rm_kind('F01F01_ET_RM_01', building_type: 'subway')
    assert_equal :other, catalog.rm_kind('F01F01_IP_RM_23', building_type: 'subway')
  end

  def test_missing_catalog_uses_requested_static_rules
    Dir.mktmpdir do |directory|
      catalog = Catalog.load(path: File.join(directory, 'tag_catalog.json'))

      assert_equal :door, catalog.rm_kind('F01F01_RM_DR', building_type: 'subway')
      assert_equal :structure, catalog.modeling_kind('F01F01_IS_PL', building_type: 'public')
      assert_equal :door, catalog.modeling_kind('F01F01_IS_DR', building_type: 'public')
      assert_equal :window, catalog.modeling_kind('F01F01_IS_WD', building_type: 'public')
      assert_equal :structure, catalog.modeling_kind('F01F01_IS_WL', building_type: 'public')
      assert_equal :movement, catalog.modeling_kind('F01F01_MV_FC_01', building_type: 'public')
      assert_equal :movement, catalog.modeling_kind('F01F01_MV_FC_03', building_type: 'public')
      assert_nil catalog.modeling_kind('F01F01_MV_FC_02', building_type: 'public')
      assert_equal :movement, catalog.modeling_kind('F01F01_MV_FC_02', building_type: 'subway')
      assert_nil catalog.error
      assert_equal :fallback, catalog.source
      refute catalog.catalog_available?
      refute catalog.catalog_error?
    end
  end

  def test_tag_validation_uses_full_catalog_and_exposes_ff_classification
    catalog = Catalog.new([
      row('지하철', 'FF', 'HY_01', '소화전'),
      row('공공시설건물', 'IS', 'WL', '벽')
    ], source: 'tag_catalog.json')

    parsed = catalog.parse_tag('F01F01_FF_HY_01')

    assert_equal 'FF', parsed[:classification1]
    assert_equal 'HY_01', parsed[:classification2]
    assert catalog.valid_tag?('F01F01_FF_HY_01', building_type: 'subway')
    refute catalog.valid_tag?('F01F01_FF_HY_01', building_type: 'public')
    assert catalog.valid_tag?('B01F02_IS_WL', building_type: 'public')
    refute catalog.valid_tag?('invalid', building_type: 'public')
  end

  def test_existing_invalid_catalog_is_reported_instead_of_using_format_fallback
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'tag_catalog.json')
      File.write(path, '{invalid')

      catalog = Catalog.load(path: path)

      assert catalog.catalog_error?
      refute catalog.catalog_available?
      assert_equal :invalid, catalog.source
      refute_nil catalog.error
    end
  end

  def test_only_the_official_tag_catalog_filename_is_loaded
    Dir.mktmpdir do |directory|
      legacy_directory = File.join(directory, 'TagHelper')
      Dir.mkdir(legacy_directory)
      File.write(
        File.join(legacy_directory, 'catalog.json'),
        JSON.generate(categories: [row('지하철', 'FF', 'HY_01', '소화전')])
      )

      catalog = Catalog.load(path: File.join(directory, 'tag_catalog.json'))

      assert_equal :fallback, catalog.source
      refute catalog.catalog_available?
    end
  end

  def test_shared_file_is_loaded_as_utf8_json
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'tag_catalog.json')
      File.write(path, JSON.generate(categories: [row('공공시설건물', 'MV', 'FC_09', '계단')]))

      catalog = Catalog.load(path: path)

      assert_equal :movement, catalog.modeling_kind('F01F01_MV_FC_09', building_type: '공공기관')
      assert_nil catalog.modeling_kind('F01F01_MV_FC_01', building_type: 'public')
      assert_equal path, catalog.source
    end
  end

  private

  def row(division, major_code, minor_code, minor_category)
    {
      'division' => division,
      'major_code' => major_code,
      'minor_code' => minor_code,
      'minor_category' => minor_category
    }
  end
end
