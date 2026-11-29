#!/usr/bin/env ruby

require "date"
require "open3"
require "set"
require "yaml"

Document = Struct.new(:path, :data, :original_data, :body, :frontmatter_yaml)

class OrderedContentSync
  def run
    home = read_document("content/_index.md")
    volumes = load_collection("content/volumes")
    chapters = load_collection("content/chapters")
    cards = load_collection("content/cards")

    sync_home_volumes(home, volumes)
    sync_collection(volumes, chapters, "chapters", "volume")
    sync_collection(chapters, cards, "cards", "chapter")
    assign_site_orders(home, volumes, chapters, cards)

    updated = ([home] + volumes + chapters + cards).select do |document|
      document.data != document.original_data || needs_formatting?(document)
    end
    updated.each { |document| write_document(document) }
    puts "Synchronized ordered references; updated #{updated.length} files."
  end

  private

  def load_collection(directory)
    Dir.glob(File.join(directory, "*.md"))
      .reject { |path| File.basename(path) == "_index.md" }
      .map { |path| read_document(path) }
  end

  def read_document(path)
    text = File.read(path)
    match = text.match(/\A---[ \t]*\r?\n(.*?)\r?\n---[ \t]*\r?\n?(.*)\z/m)
    raise "Missing YAML front matter in #{path}" unless match

    data = YAML.safe_load(match[1], permitted_classes: [Date, Time], aliases: true) || {}
    raise "Expected YAML mapping in #{path}" unless data.is_a?(Hash)

    Document.new(path, data, data.dup, match[2], match[1])
  end

  def sync_home_volumes(home, volumes)
    current = Array(home.data["volumes"]).map(&:to_s)
    valid_paths = volumes.map(&:path).to_set
    retained = current.uniq.select { |path| valid_paths.include?(path) }
    missing = volumes.reject { |volume| retained.include?(volume.path) }

    if home.data.key?("volumes")
      missing.sort_by! { |volume| [-last_changed_at(volume.path), volume.path] }
    else
      missing.sort_by! do |volume|
        legacy_order = volume.data["order"]
        if legacy_order
          [0, legacy_order.to_i, volume.path]
        else
          [1, -last_changed_at(volume.path), volume.path]
        end
      end
    end

    ordered_paths = missing.map(&:path) + retained
    home.data["volumes"] = ordered_paths unless ordered_paths == current
  end

  def needs_formatting?(document)
    document.frontmatter_yaml.end_with?("\n") || document.body.start_with?("\n")
  end

  def sync_collection(parents, children, list_field, parent_field)
    parent_by_path = parents.to_h { |parent| [parent.path, parent] }
    assigned = children.group_by { |child| child.data[parent_field].to_s }

    parents.each do |parent|
      current = Array(parent.data[list_field]).map(&:to_s)
      children_for_parent = assigned.fetch(parent.path, [])
      valid_paths = children_for_parent.map(&:path).to_set

      retained = current.uniq.select { |path| valid_paths.include?(path) }
      missing = children_for_parent.reject { |child| retained.include?(child.path) }
      missing.sort_by! { |child| [-last_changed_at(child.path), child.path] }

      ordered_paths = missing.map(&:path) + retained
      parent.data[list_field] = ordered_paths unless ordered_paths == current
    end

    children.each do |child|
      next if parent_by_path.key?(child.data[parent_field].to_s)

      child.data.delete("order")
    end
  end

  def assign_site_orders(home, volumes, chapters, cards)
    volumes_by_path = volumes.to_h { |volume| [volume.path, volume] }
    chapters_by_path = chapters.to_h { |chapter| [chapter.path, chapter] }
    cards_by_path = cards.to_h { |card| [card.path, card] }
    ordered_volume_paths = Array(home.data["volumes"]).map(&:to_s)
    ordered_volumes = ordered_volume_paths.map { |path| volumes_by_path.fetch(path) }

    ordered_volumes.each_with_index do |volume, index|
      volume.data["order"] = index + 1
    end
    (volumes - ordered_volumes).each { |volume| volume.data.delete("order") }

    ordered_chapters = []
    chapter_order = 0
    ordered_volumes.each do |volume|
      Array(volume.data["chapters"]).each do |path|
        chapter = chapters_by_path.fetch(path.to_s)
        chapter_order += 1
        chapter.data["order"] = chapter_order
        ordered_chapters << chapter
      end
    end
    (chapters - ordered_chapters).each { |chapter| chapter.data.delete("order") }

    ordered_cards = []
    card_order = 0
    ordered_chapters.each do |chapter|
      Array(chapter.data["cards"]).each do |path|
        card = cards_by_path.fetch(path.to_s)
        card_order += 1
        card.data["order"] = card_order
        ordered_cards << card
      end
    end
    (cards - ordered_cards).each { |card| card.data.delete("order") }
  end

  def last_changed_at(path)
    output, status = Open3.capture2("git", "log", "-1", "--format=%ct", "--", path)
    status.success? ? output.to_i : 0
  end

  def write_document(document)
    yaml = YAML.dump(document.data, line_width: -1)
      .sub(/\A---\s*\n/, "")
      .sub(/\n\.\.\.\s*\z/, "")
      .sub(/\n+\z/, "")
      .gsub(/^(- )/, "  \\1")
    body = document.body.sub(/\A\r?\n/, "")
    File.write(document.path, "---\n#{yaml}\n---\n#{body}")
  end
end

OrderedContentSync.new.run
