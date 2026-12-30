module gui

import log
import net.http
import hash
import os
import time

@[minify]
struct ImageView implements View {
	ImageCfg
mut:
	content []View // not used
}

@[minify]
pub struct ImageCfg {
	A11yCfg
	SizeCfg
pub:
	id        string
	src       string
	on_click  fn (&Layout, mut Event, mut Window)    = unsafe { nil }
	on_hover  fn (mut Layout, mut Event, mut Window) = unsafe { nil }
	invisible bool
}

fn (mut iv ImageView) generate_layout(mut window Window) Layout {
	// window.stats.increment_layouts()
	window.stats.increment_image_views()

	mut image_path := iv.src
	is_url := iv.src.starts_with('http://') || iv.src.starts_with('https://')

	if is_url {
		// Calculate cache path using hash only (extension determined
		// by Content-Type during download).
		hash_sum := hash.sum64(iv.src.bytes(), 0).hex()
		cache_dir := os.join_path(os.temp_dir(), 'gui_cache', 'images')
		if !os.exists(cache_dir) {
			os.mkdir_all(cache_dir) or {}
		}
		base_path := os.join_path(cache_dir, hash_sum)
		cache_path := find_cached_image(base_path)

		if cache_path.len > 0 {
			if cache_path.ends_with('.svg') {
				mut sv := SvgView{
					file_name: cache_path
					width:     iv.width
					height:    iv.height
				}
				return sv.generate_layout(mut window)
			}
			image_path = cache_path
		} else {
			// Check if already downloading
			mut downloads := state_map[string, i64](mut window, ns_active_downloads, cap_moderate)
			if !downloads.contains(iv.src) {
				downloads.set(iv.src, time.now().unix())
				// Resolve optional auth header at dispatch time (main thread)
				auth_header := if f := window.view_state.image_auth_header_fn {
					f(iv.src)
				} else {
					''
				}
				image_url := iv.src
				window.suspend_layout_callback_tracking(fn [image_url, base_path, auth_header, mut window] () {
					spawn download_image(image_url, base_path, auth_header, mut window)
				}) or { panic(err) }
			}
			mut layout := Layout{
				shape: &Shape{
					shape_type: .rectangle
					id:         iv.id
					width:      if iv.width > 0 { iv.width } else { 100 }
					height:     if iv.height > 0 { iv.height } else { 100 }
					color:      theme().color_background
				}
			}
			apply_fixed_sizing_constraints(mut layout.shape)
			return layout
		}
	}

	loaded_image := window.load_image(image_path) or {
		log.error('${@FILE_LINE} > ${err.msg()}')
		mut error_text := text(
			text:       '[missing: ${iv.src}]'
			text_style: TextStyle{
				...gui_theme.text_style
				color: magenta
			}
		)
		return error_text.generate_layout(mut window)
	}

	width := if iv.width > 0 { iv.width } else { loaded_image.width }
	height := if iv.height > 0 { iv.height } else { loaded_image.height }

	mut events := unsafe { &EventHandlers(nil) }
	if iv.on_click != unsafe { nil } || iv.on_hover != unsafe { nil } {
		events = &EventHandlers{
			on_click: iv.on_click
			on_hover: iv.on_hover
		}
	}
	mut layout := Layout{
		shape: &Shape{
			shape_type: .image
			id:         iv.id
			a11y_role:  .image
			a11y:       unsafe { make_a11y_info(a11y_label(iv.a11y_label, iv.id), iv.a11y_description) }
			resource:   image_path
			width:      width
			min_width:  iv.min_width
			max_width:  iv.max_width
			height:     height
			min_height: iv.min_height
			max_height: iv.max_height
			events:     events
		}
	}
	apply_fixed_sizing_constraints(mut layout.shape)

	return layout
}

struct ImageFetchResult {
	err_msg string
	is_err  bool
}

// download_image downloads a remote image to a local cache path.
// base_path has no extension; extension is determined from
// Content-Type header. Validates size (<50MB) and type (image/*).
// auth_header, when non-empty, is sent as the Authorization header.
fn download_image(url string, base_path string, auth_header string, mut w Window) {
	spawn fn [url, base_path, auth_header, mut w] () {
		ch := chan ImageFetchResult{}

		spawn fn [url, base_path, auth_header, ch] () {
			max_size := i64(50 * 1024 * 1024)

			// Use a request with optional auth so restricted images (e.g.
			// Zulip /user_uploads/) are accessible.
			mut head_req := http.Request{
				method: .head
				url:    url
			}
			if auth_header.len > 0 {
				head_req.add_header(.authorization, auth_header)
			}
			head := head_req.do() or {
				ch <- ImageFetchResult{
					err_msg: 'Failed to fetch image headers for ${url}: ${err}'
					is_err:  true
				}
				return
			}

			// Validate content length
			content_length := head.header.get(.content_length) or { '0' }.i64()
			if content_length > max_size {
				ch <- ImageFetchResult{
					err_msg: 'Image too large (${content_length} bytes > ${max_size} bytes): ${url}'
					is_err:  true
				}
				return
			}

			// Validate content type — some servers omit Content-Type on HEAD;
			// allow an empty type and rely on the GET response below.
			ct_head := head.header.get(.content_type) or { '' }
			if ct_head.len > 0 && !ct_head.starts_with('image/') {
				ch <- ImageFetchResult{
					err_msg: 'Invalid content type for image (expected image/*): ${url}'
					is_err:  true
				}
				return
			}

			// Download file using a GET request with optional auth
			mut get_req := http.Request{
				method: .get
				url:    url
			}
			if auth_header.len > 0 {
				get_req.add_header(.authorization, auth_header)
			}
			resp := get_req.do() or {
				ch <- ImageFetchResult{
					err_msg: 'Failed to download image ${url}: ${err}'
					is_err:  true
				}
				return
			}
			if resp.status_code != 200 {
				ch <- ImageFetchResult{
					err_msg: 'Image download returned HTTP ${resp.status_code}: ${url}'
					is_err:  true
				}
				return
			}

			// Determine extension from Content-Type (prefer GET response)
			ct := resp.header.get(.content_type) or { ct_head }
			if ct.len > 0 && !ct.starts_with('image/') {
				ch <- ImageFetchResult{
					err_msg: 'Invalid content type for image (expected image/*): ${url}'
					is_err:  true
				}
				return
			}

			path := base_path + content_type_to_ext(if ct.len > 0 { ct } else { 'image/png' })
			os.write_file(path, resp.body) or {
				ch <- ImageFetchResult{
					err_msg: 'Failed to write cached image ${path}: ${err}'
					is_err:  true
				}
				return
			}

			ch <- ImageFetchResult{
				is_err: false
			}
		}()

		// Wait for result with 30s timeout (images can be large)
		mut fetch_res := ImageFetchResult{
			is_err:  true
			err_msg: 'Image download timed out: ${url}'
		}

		select {
			res := <-ch {
				fetch_res = res
			}
			30 * time.second {
				// use default timeout value
			}
		}

		if fetch_res.is_err {
			log.error(fetch_res.err_msg)
			w.queue_command(fn [url] (mut w Window) {
				mut dl := state_map[string, i64](mut w, ns_active_downloads, cap_moderate)
				dl.delete(url)
			})
			return
		}

		// Remove from active downloads (thread-safe)
		w.queue_command(fn [url] (mut w Window) {
			mut dl := state_map[string, i64](mut w, ns_active_downloads, cap_moderate)
			dl.delete(url)
			w.update_window()
		})
	}()
}

// content_type_to_ext maps Content-Type to file extension.
fn content_type_to_ext(ct string) string {
	if ct.starts_with('image/svg+xml') {
		return '.svg'
	}
	if ct.starts_with('image/png') {
		return '.png'
	}
	if ct.starts_with('image/jpeg') {
		return '.jpg'
	}
	if ct.starts_with('image/gif') {
		return '.gif'
	}
	if ct.starts_with('image/webp') {
		return '.webp'
	}
	if ct.starts_with('image/bmp') {
		return '.bmp'
	}
	return '.png'
}

// find_cached_image searches for a cached image file with any
// valid extension matching the given base path (hash without ext).
fn find_cached_image(base_path string) string {
	for ext in ['.png', '.jpg', '.jpeg', '.gif', '.bmp', '.webp', '.svg'] {
		candidate := base_path + ext
		if os.exists(candidate) {
			return candidate
		}
	}
	return ''
}

// image creates a new image view from the provided configuration.
// It displays the specified image file. Supports local paths and remote http/https URLs.
// Remote images are cached locally and validated (max 50MB, image/* type).
// If cfg.invisible is true, it returns an invisible ContainerView instead.
pub fn image(cfg ImageCfg) View {
	if cfg.invisible {
		return invisible_container_view()
	}
	return ImageView{
		id:         cfg.id
		src:        cfg.src
		width:      cfg.width
		min_width:  cfg.min_width
		max_width:  cfg.max_width
		height:     cfg.height
		min_height: cfg.min_height
		max_height: cfg.max_height
		invisible:  cfg.invisible
		on_click:   cfg.left_click()
		on_hover:   cfg.on_hover
	}
}

fn (cfg &ImageCfg) left_click() fn (&Layout, mut Event, mut Window) {
	if cfg.on_click == unsafe { nil } {
		return cfg.on_click
	}
	on_click := cfg.on_click
	return fn [on_click] (layout &Layout, mut e Event, mut w Window) {
		if e.mouse_button == .left {
			on_click(layout, mut e, mut w)
		}
	}
}
