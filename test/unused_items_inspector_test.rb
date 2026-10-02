# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/inspectors/unused_items_inspector'

class UnusedItemsInspectorTest < Minitest::Test
  class Collection
    include Enumerable

    attr_reader :items

    def initialize(items = [])
      @items = items
    end

    def each(&block)
      items.each(&block)
    end

    def to_a
      items.dup
    end

    def remove(item)
      !items.delete(item).nil?
    end
  end

  class Definitions < Collection
    def purge_unused
      items.delete_if { |definition| definition.count_instances.zero? && !definition.image? }
      self
    end
  end

  class Layers < Collection
    def [](index)
      items[index] if index.is_a?(Integer)
    end
  end

  class Styles < Collection
    attr_accessor :selected_style

    def remove_style(style)
      items.delete(style)
      nil
    end
  end

  class Environments < Collection
    attr_accessor :current
  end

  Asset = Struct.new(:persistent_id, :name, keyword_init: true) do
    def display_name
      name
    end
  end

  class Definition < Asset
    attr_reader :entities, :guid

    def initialize(persistent_id:, name:, instance_count:, image: false, entities: [])
      super(persistent_id: persistent_id, name: name)
      @instance_count = instance_count
      @image = image
      @entities = entities
      @guid = "guid-#{persistent_id}"
    end

    def count_instances
      @instance_count
    end

    def image?
      @image
    end
  end

  Entity = Struct.new(:material, :back_material, :layer, keyword_init: true)
  Page = Struct.new(:environment, :style, :uses_environment, :uses_style, keyword_init: true) do
    def use_environment?
      uses_environment
    end

    def use_style?
      uses_style
    end
  end

  Model = Struct.new(
    :definitions,
    :materials,
    :layers,
    :environments,
    :styles,
    :pages,
    :entities,
    :path,
    keyword_init: true
  )

  def setup
    @default_tag = Asset.new(persistent_id: 1, name: 'Untagged')
    @used_tag = Asset.new(persistent_id: 2, name: 'Used Tag')
    @unused_tag = Asset.new(persistent_id: 3, name: 'Unused Tag')
    @used_material = Asset.new(persistent_id: 10, name: 'Used Material')
    @unused_material = Asset.new(persistent_id: 11, name: 'Unused Material')
    @current_environment = Asset.new(persistent_id: 20, name: 'Current Environment')
    @scene_environment = Asset.new(persistent_id: 21, name: 'Scene Environment')
    @unused_environment = Asset.new(persistent_id: 22, name: 'Unused Environment')
    @selected_style = Asset.new(persistent_id: 30, name: 'Selected Style')
    @scene_style = Asset.new(persistent_id: 31, name: 'Scene Style')
    @unused_style = Asset.new(persistent_id: 32, name: 'Unused Style')
    @used_definition = Definition.new(persistent_id: 40, name: 'Used Definition', instance_count: 1)
    @orphan_definition = Definition.new(persistent_id: 41, name: 'Orphan Definition', instance_count: 0)
    @internal_definition = Definition.new(
      persistent_id: 42,
      name: 'Internal Orphan Definition',
      instance_count: 0
    )
    @image_definition = Definition.new(
      persistent_id: 43,
      name: 'Image Definition',
      instance_count: 0,
      image: true
    )
    @entity = Entity.new(
      material: @used_material,
      back_material: nil,
      layer: @used_tag
    )
    @environments = Environments.new([
      @current_environment,
      @scene_environment,
      @unused_environment
    ])
    @environments.current = @current_environment
    @styles = Styles.new([@selected_style, @scene_style, @unused_style])
    @styles.selected_style = @selected_style
    @page = Page.new(
      environment: @scene_environment,
      style: @scene_style,
      uses_environment: true,
      uses_style: true
    )
    @model = Model.new(
      definitions: Definitions.new([
        @used_definition,
        @orphan_definition,
        @internal_definition,
        @image_definition
      ]),
      materials: Collection.new([@used_material, @unused_material]),
      layers: Layers.new([@default_tag, @used_tag, @unused_tag]),
      environments: @environments,
      styles: @styles,
      pages: Collection.new([@page]),
      entities: Collection.new([@entity]),
      path: 'C:/models/sample.skp'
    )
    @inspector = SeoulSpaceVerify::UnusedItemsInspector.new
  end

  def test_inspection_lists_only_unreferenced_model_assets
    result = @inspector.inspect(@model)
    checks = result[:rules].first[:checks].to_h { |check| [check[:id], check] }

    assert_equal 6, result[:issue_count]
    assert_equal 6, result[:warning_count]
    assert_equal 0, result[:error_count]
    refute result[:passed]
    orphan_check = checks.fetch('orphan_definitions')
    assert_equal 2, orphan_check[:count]
    assert orphan_check[:bulk_only]
    refute orphan_check[:show_details]
    assert_empty orphan_check[:items]
    assert_equal ['Unused Material'], names(checks.fetch('unused_materials'))
    assert_equal ['Unused Tag'], names(checks.fetch('unused_tags'))
    assert_equal ['Unused Environment'], names(checks.fetch('unused_environments'))
    assert_equal ['Unused Style'], names(checks.fetch('unused_styles'))
    assert_equal 'sample.skp', result.dig(:root, :name)
  end

  def test_selected_cleanup_removes_only_currently_unused_requested_items
    assert_equal 1, @inspector.remove(
      @model,
      'unused_materials',
      [@used_material.persistent_id, @unused_material.persistent_id]
    )
    assert_equal [@used_material], @model.materials.to_a

    assert_equal 1, @inspector.remove(@model, 'unused_tags', [@unused_tag.persistent_id])
    assert_equal [@default_tag, @used_tag], @model.layers.to_a

    assert_equal 1, @inspector.remove(
      @model,
      'unused_environments',
      [@current_environment.persistent_id, @unused_environment.persistent_id]
    )
    assert_equal [@current_environment, @scene_environment], @model.environments.to_a

    assert_equal 1, @inspector.remove(@model, 'unused_styles', [@unused_style.persistent_id])
    assert_equal [@selected_style, @scene_style], @model.styles.to_a
  end

  def test_orphan_definition_cleanup_is_always_bulk
    assert_equal 2, @inspector.remove(@model, 'orphan_definitions', [])
    assert_equal [@used_definition, @image_definition], @model.definitions.to_a
  end

  def test_assets_inside_an_orphan_definition_become_unused_after_definition_purge
    orphan_material = Asset.new(persistent_id: 12, name: 'Orphan Material')
    orphan_tag = Asset.new(persistent_id: 4, name: 'Orphan Tag')
    @model.materials.items << orphan_material
    @model.layers.items << orphan_tag
    @orphan_definition.entities << Entity.new(
      material: orphan_material,
      back_material: nil,
      layer: orphan_tag
    )

    before = checks_by_id(@inspector.inspect(@model))
    refute_includes names(before.fetch('unused_materials')), 'Orphan Material'
    refute_includes names(before.fetch('unused_tags')), 'Orphan Tag'

    @inspector.remove(@model, 'orphan_definitions', [])
    after = checks_by_id(@inspector.inspect(@model))
    assert_includes names(after.fetch('unused_materials')), 'Orphan Material'
    assert_includes names(after.fetch('unused_tags')), 'Orphan Tag'
  end

  def test_cleanup_rechecks_usage_before_removing_a_stale_result
    @entity.material = @unused_material

    assert_equal 0, @inspector.remove(
      @model,
      'unused_materials',
      [@unused_material.persistent_id]
    )
    assert_includes @model.materials.to_a, @unused_material
  end

  def test_incremental_session_publishes_one_completed_rule
    session = @inspector.begin_inspection(@model, ['unused_items'])
    payload = session.advance

    assert_equal 1, session.total_steps
    assert payload[:completed]
    assert_equal 'unused_items', payload[:rule_id]
    assert_equal 6, payload[:issue_count]
    assert_equal payload[:inspection][:rules].first, payload[:rule]
  end

  private

  def names(check)
    check[:items].map { |item| item[:name] }
  end

  def checks_by_id(result)
    result[:rules].first[:checks].to_h { |check| [check[:id], check] }
  end
end
