# frozen_string_literal: true
# encoding: UTF-8

require 'json'

module SeoulSpaceVerify
  # Reads the Tag Helper shared catalog without depending on Tag Helper's load order.
  class RmModelingTagCatalog
    BUILDING_ALIASES = {
      'subway' => 'subway',
      '지하철' => 'subway',
      'public' => 'public',
      '공공기관' => 'public',
      '공공시설건물' => 'public'
    }.freeze
    BUILDING_DIVISIONS = {
      '지하철' => 'subway',
      '공공기관' => 'public',
      '공공시설건물' => 'public'
    }.freeze
    COMMON_DIVISIONS = %w[구조 공통].freeze
    RM_KIND_ORDER = %i[other door window stair].freeze
    RM_KIND_NAMES = {
      '기타공간' => :other,
      '문' => :door,
      '창문' => :window,
      '계단' => :stair
    }.freeze
    MOVEMENT_NAMES = %w[계단 에스컬레이터].freeze
    MODELING_KIND_NAMES = {
      '문' => :door,
      '창문' => :window
    }.freeze
    FALLBACK_RM_CODES = {
      'subway' => {
        'RM_DR' => :door,
        'RM_WD' => :window,
        'IP_RM_05' => :stair,
        'IP_RM_23' => :other,
        'ET_RM_01' => :other
      }.freeze,
      'public' => {
        'RM_DR' => :door,
        'RM_WD' => :window,
        'IP_RM_05' => :stair,
        'IP_RM_23' => :other,
        'ET_RM_01' => :other
      }.freeze
    }.freeze
    FALLBACK_MOVEMENT_CODES = {
      'subway' => %w[MV_FC_02 MV_FC_03].freeze,
      'public' => %w[MV_FC_01 MV_FC_03].freeze
    }.freeze
    TAG_PATTERN = /\A(?<floor>[FB]\d{2}[FB]\d{2})_(?<major>[A-Z0-9]+)_(?<minor>[A-Z0-9]+(?:_[A-Z0-9]+)*)\z/i.freeze

    attr_reader :path, :error, :source

    def self.default_path
      base = ENV['APPDATA'].to_s.strip
      base = File.join(Dir.home, 'AppData', 'Roaming') if base.empty?
      version = if defined?(Sketchup) && Sketchup.respond_to?(:version)
                  "SketchUp #{Sketchup.version.to_s.split('.').first}"
                else
                  'SketchUp 2026'
                end
      File.join(base, 'SketchUp', version, 'SketchUp', 'SeoulSpace', 'tag_catalog.json')
    end

    def self.load(path: default_path)
      return new([], path: path, source: :fallback) unless File.file?(path)

      data = JSON.parse(File.read(path, encoding: 'bom|utf-8'))
      categories = data['categories'] if data.is_a?(Hash)
      raise '객체코드표의 categories 형식이 올바르지 않습니다.' unless categories.is_a?(Array)
      raise '객체코드표에 분류 항목이 없습니다.' if categories.empty?

      new(categories, path: path, source: path)
    rescue StandardError => e
      new([], path: path, error: e.message, source: :invalid)
    end

    def initialize(categories, path: nil, error: nil, source: :catalog)
      @path = path
      @error = error
      @source = source
      @rm_codes = building_hash { {} }
      @modeling_codes = building_hash { {} }
      @movement_codes = building_hash { {} }
      @valid_codes = building_hash { {} }
      Array(categories).each { |row| add_row(row) }
      install_fallback_rules if Array(categories).empty?
      freeze_rules
    end

    def catalog_available?
      source != :fallback && source != :invalid
    end

    def catalog_error?
      source == :invalid
    end

    def normalize_building_type(value)
      BUILDING_ALIASES.fetch(value.to_s.strip, 'subway')
    end

    def rm_kind(tag_name, building_type:)
      code = tag_code(tag_name)
      return nil unless code

      @rm_codes.fetch(normalize_building_type(building_type)).fetch(code, nil)
    end

    def modeling_obstacle?(tag_name, building_type:)
      !modeling_kind(tag_name, building_type: building_type).nil?
    end

    def modeling_kind(tag_name, building_type:)
      code = tag_code(tag_name)
      return nil unless code

      building = normalize_building_type(building_type)
      return @modeling_codes.fetch(building)[code] if @modeling_codes.fetch(building).key?(code)
      if code.start_with?('IS_')
        return :door if code.end_with?('_DR')
        return :window if code.end_with?('_WD')

        return :structure
      end

      return :movement if @movement_codes.fetch(building).key?(code)

      nil
    end

    def parse_tag(tag_name)
      match = TAG_PATTERN.match(tag_name.to_s.strip)
      return nil unless match

      floor = match[:floor].upcase
      major = match[:major].upcase
      minor = match[:minor].upcase
      {
        floor: floor,
        classification1: major,
        classification2: minor,
        code: "#{major}_#{minor}",
        normalized: "#{floor}_#{major}_#{minor}"
      }
    end

    def valid_tag?(tag_name, building_type:)
      parsed = parse_tag(tag_name)
      return false unless parsed
      return true unless catalog_available?

      building = normalize_building_type(building_type)
      @valid_codes.fetch(building).key?(parsed[:code])
    end

    private

    def building_hash
      %w[subway public].to_h { |building| [building, yield] }
    end

    def add_row(raw)
      row = stringify_keys(raw)
      division = row['division'].to_s.strip
      buildings = COMMON_DIVISIONS.include?(division) ? %w[subway public] : [BUILDING_DIVISIONS[division]].compact
      return if buildings.empty?

      major_code = row['major_code'].to_s.strip.upcase
      minor_code = row['minor_code'].to_s.strip.upcase
      return if major_code.empty? || minor_code.empty?

      code = "#{major_code}_#{minor_code}"
      buildings.each { |building| @valid_codes[building][code] = true }
      name = normalized_category_name(row['minor_category'])
      kind = RM_KIND_NAMES[name]
      if kind && rm_space_code?(major_code, minor_code)
        buildings.each { |building| @rm_codes[building][code] = kind }
      end

      if major_code == 'IS'
        modeling_kind = MODELING_KIND_NAMES.fetch(name, :structure)
        buildings.each { |building| @modeling_codes[building][code] = modeling_kind }
      end

      return unless MOVEMENT_NAMES.include?(name) && major_code == 'MV' && minor_code.start_with?('FC_')

      buildings.each { |building| @movement_codes[building][code] = true }
    end

    def install_fallback_rules
      FALLBACK_RM_CODES.each do |building, codes|
        @rm_codes[building].merge!(codes)
      end
      FALLBACK_MOVEMENT_CODES.each do |building, codes|
        codes.each { |code| @movement_codes[building][code] = true }
      end
    end

    def freeze_rules
      @rm_codes.each_value(&:freeze)
      @modeling_codes.each_value(&:freeze)
      @movement_codes.each_value(&:freeze)
      @valid_codes.each_value(&:freeze)
      @rm_codes.freeze
      @modeling_codes.freeze
      @movement_codes.freeze
      @valid_codes.freeze
      freeze
    end

    def tag_code(tag_name)
      parsed = parse_tag(tag_name)
      parsed && parsed[:code]
    end

    def normalized_category_name(value)
      value.to_s.gsub(/\s+/, '').sub(/(?:\(공간\)|（공간）)\z/, '')
    end

    def rm_space_code?(major_code, minor_code)
      major_code == 'RM' || minor_code == 'RM' || minor_code.start_with?('RM_')
    end

    def stringify_keys(raw)
      (raw || {}).each_with_object({}) { |(key, value), memo| memo[key.to_s] = value }
    end
  end
end
