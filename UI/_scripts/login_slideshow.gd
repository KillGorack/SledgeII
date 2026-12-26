extends Control
class_name LoginSlideshow

# The arenas floating behind the login card, one at a time with a slow fade between them. First the arena the player had
# selected last, then the best liked ones.
#
# The map list only arrives after logging in, so what to show is remembered from the visit before: index.gd calls
# remember_popular() when the list comes in and remember_current() when an arena is picked. A computer that has never
# logged in has nothing to show yet, just the sky.
#
# The pictures are the ones the arena list shows. Each is downloaded once: its dark background is cut away (_cut_out) and
# the result is kept in CACHE_DIR for good, so the login screen normally asks the server for nothing.

const MEMORY_PATH := "user://login_arenas.cfg"
const CACHE_DIR := "user://login_arenas/"
const PICTURE_URL := "https://www.killgorack.com/PX4/downloader.php?ap=tanarusmaps&id=%d&type=game_thumb&cn=fls"
# What the server sends for an arena without a picture is its own "no image" sign, known by its odd size.
const NO_PICTURE_SIZE := Vector2i(322, 181)
const HOW_MANY := 8
# The pictures are small; they are enlarged smoothly to this width before they are kept.
const PICTURE_WIDTH := 1280

@export var hold_seconds := 10.0
@export var fade_seconds := 3.0

# Arenas the server had no usable picture for, so they are not asked for again until the game is restarted.
static var _missing: Dictionary = {}

var _ids: Array[int] = []
var _at := -1
var _front: TextureRect
var _back: TextureRect
var _tween: Tween
var _running := false


# The best liked arenas in the server's list. Between equals (most have no votes yet) the ones already remembered come
# first and the rest are random, so the set stays the same from visit to visit and its pictures are already here.
static func remember_popular(rows: Array) -> void:
	var listed := rows.filter(func(row) -> bool: return int(row.tan_prepared) == 1)
	listed.shuffle()
	var score := func(row) -> int: return int(row.get("likes", 0)) - int(row.get("dislikes", 0))
	var cfg := ConfigFile.new()
	cfg.load(MEMORY_PATH) # nothing there yet is fine
	var known := Array(cfg.get_value("arenas", "popular", []))
	listed.sort_custom(func(a, b) -> bool:
		if score.call(a) != score.call(b):
			return score.call(a) > score.call(b)
		return known.has(int(a.tan_id)) and not known.has(int(b.tan_id)))
	_remember("popular", listed.slice(0, HOW_MANY).map(func(row) -> int: return int(row.tan_id)))


static func remember_current(tan_id: int) -> void:
	_remember("current", tan_id)


static func _remember(key: String, value: Variant) -> void:
	var cfg := ConfigFile.new()
	cfg.load(MEMORY_PATH) # nothing there yet is fine
	if cfg.has_section_key("arenas", key) and cfg.get_value("arenas", key) == value:
		return
	cfg.set_value("arenas", key, value)
	var err := cfg.save(MEMORY_PATH)
	if err != OK:
		push_warning("Couldn't remember the login screen's arenas (%s)" % error_string(err))


func _ready() -> void:
	var cfg := ConfigFile.new()
	cfg.load(MEMORY_PATH)
	for id in [cfg.get_value("arenas", "current", -1)] + Array(cfg.get_value("arenas", "popular", [])):
		if int(id) > 0 and not _ids.has(int(id)):
			if not _missing.has(int(id)):
				_ids.append(int(id))
	_back = _add_layer()
	_front = _add_layer()
	visibility_changed.connect(_run)
	_run()


func _add_layer() -> TextureRect:
	var layer := TextureRect.new()
	layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	layer.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.use_parent_material = true
	layer.modulate.a = 0.0
	add_child(layer)
	return layer


# Goes round for as long as the login screen is showing. An arena without a usable picture is dropped.
func _run() -> void:
	if _running or not is_visible_in_tree():
		return
	_running = true
	while is_inside_tree() and is_visible_in_tree() and not _ids.is_empty():
		var next := (_at + 1) % _ids.size()
		if next == _at:
			break # only the one
		var texture: Texture2D = await _picture(_ids[next])
		if not is_inside_tree():
			return
		if texture == null:
			_missing[_ids[next]] = true
			_ids.remove_at(next)
			_at = next - 1
			continue
		_at = next
		_fade_to(texture)
		await get_tree().create_timer(hold_seconds + fade_seconds).timeout
	_running = false


func _fade_to(texture: Texture2D) -> void:
	var leaving := _front
	_front = _back
	_back = leaving
	_front.texture = texture
	if _tween:
		_tween.kill()
	_tween = create_tween().set_parallel().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_tween.tween_property(_front, "modulate:a", 1.0, fade_seconds)
	_tween.tween_property(_back, "modulate:a", 0.0, fade_seconds)


# The arena's cut-out picture: the kept one, or downloaded and cut out now. Null if there is none to be had.
func _picture(tan_id: int) -> Texture2D:
	var path := CACHE_DIR + "%d.webp" % tan_id
	if FileAccess.file_exists(path):
		var kept := Image.load_from_file(path)
		if kept != null and not kept.is_empty():
			return ImageTexture.create_from_image(kept)
	var request := HTTPRequest.new()
	request.timeout = 15.0
	add_child(request)
	if request.request(PICTURE_URL % tan_id) != OK:
		request.queue_free()
		return null
	var answer: Array = await request.request_completed
	request.queue_free()
	if answer[0] != HTTPRequest.RESULT_SUCCESS or answer[1] != 200:
		return null
	var body: PackedByteArray = answer[3]
	var image := CreativeThumbnail.decode(body)
	if image == null or image.get_size() == NO_PICTURE_SIZE:
		return null
	# Off the main thread: it looks at every pixel.
	var result: Array[Image] = []
	var task := WorkerThreadPool.add_task(func() -> void: result.append(_cut_out(image)))
	while not WorkerThreadPool.is_task_completed(task):
		await Engine.get_main_loop().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	DirAccess.make_dir_recursive_absolute(CACHE_DIR)
	result[0].save_webp(path, true, 0.9)
	return ImageTexture.create_from_image(result[0])


# Clears the smooth, dark, bluish background the arena pictures are drawn on, working inward from the edges so dark
# spots inside the arena stay, and enlarges the result.
static func _cut_out(image: Image) -> Image:
	image.clear_mipmaps()
	image.convert(Image.FORMAT_RGB8)
	var w := image.get_width()
	var h := image.get_height()
	var rgb := image.get_data()
	var light := PackedInt32Array()
	light.resize(w * h)
	for i in w * h:
		light[i] = rgb[i * 3] + rgb[i * 3 + 1] + rgb[i * 3 + 2]

	var cleared := PackedByteArray()
	cleared.resize(w * h)
	var queue := PackedInt32Array()
	for x in w:
		queue.append(x)
		queue.append((h - 1) * w + x)
	for y in h:
		queue.append(y * w)
		queue.append(y * w + w - 1)
	var head := 0
	while head < queue.size():
		var i := queue[head]
		head += 1
		if cleared[i] == 1:
			continue
		var x := i % w
		var y := i / w
		var left := i - 1 if x > 0 else i
		var right := i + 1 if x < w - 1 else i
		var up := i - w if y > 0 else i
		var down := i + w if y < h - 1 else i
		var dark := maxi(rgb[i * 3], maxi(rgb[i * 3 + 1], rgb[i * 3 + 2])) < 52
		var bluish := rgb[i * 3 + 2] >= rgb[i * 3] + 2
		var smooth := absi(light[right] - light[left]) + absi(light[down] - light[up]) < 24
		if not (dark and bluish and smooth):
			continue
		cleared[i] = 1
		for next in [left, right, up, down]:
			if cleared[next] == 0:
				queue.append(next)

	# One pixel more all round, where the edge of the arena has blended into the background.
	var alpha := PackedByteArray()
	alpha.resize(w * h)
	for y in h:
		for x in w:
			var i := y * w + x
			var gone := cleared[i] == 1 or (x > 0 and cleared[i - 1] == 1) or (x < w - 1 and cleared[i + 1] == 1) \
					or (y > 0 and cleared[i - w] == 1) or (y < h - 1 and cleared[i + w] == 1)
			alpha[i] = 0 if gone else 255

	# Enlarged separately and joined after, so the edge comes out smooth without the background's color in it.
	var height := roundi(float(PICTURE_WIDTH) * h / w)
	image.resize(PICTURE_WIDTH, height, Image.INTERPOLATE_CUBIC)
	var mask := Image.create_from_data(w, h, false, Image.FORMAT_L8, alpha)
	mask.resize(PICTURE_WIDTH, height, Image.INTERPOLATE_CUBIC)
	image.convert(Image.FORMAT_RGBA8)
	var pixels := image.get_data()
	var mask_pixels := mask.get_data()
	for i in PICTURE_WIDTH * height:
		pixels[i * 4 + 3] = mask_pixels[i]
	return Image.create_from_data(PICTURE_WIDTH, height, false, Image.FORMAT_RGBA8, pixels)
