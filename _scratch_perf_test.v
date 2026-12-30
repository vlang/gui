module gui

import gg

fn test_scratch_pools_rtf_inline_indices_reuse_and_bound() {
	mut pools := ScratchPools{}

	mut first := pools.take_rtf_inline_indices()
	for i in 0 .. 16 {
		first << i
	}
	cap_after_first := first.cap
	ptr_after_first := first.data
	pools.put_rtf_inline_indices(mut first)

	// Warm frame reuses the exact backing buffer without reallocation.
	mut second := pools.take_rtf_inline_indices()
	assert second.len == 0
	assert second.cap == cap_after_first
	assert unsafe { second.data == ptr_after_first }
	second << 42
	pools.put_rtf_inline_indices(mut second)

	// Oversized buffer shrinks back to bounded capacity on return.
	mut oversized := []int{cap: scratch_rtf_inline_indices_retain_max + 64}
	pools.put_rtf_inline_indices(mut oversized)
	shrunk := pools.take_rtf_inline_indices()
	assert shrunk.cap == scratch_rtf_inline_indices_shrink_to
}

fn test_render_layout_culls_occluded_clipped_subtrees() {
	mut w := Window{
		renderers: []
	}
	child := Layout{
		shape: &Shape{
			shape_type: .rectangle
			x:          10
			y:          500
			width:      80
			height:     40
			color:      rgb(255, 0, 0)
		}
	}
	mut offscreen_clipped := Layout{
		shape:    &Shape{
			color:      color_transparent
			clip:       true
			shape_clip: gg.Rect{
				x:      0
				y:      480
				width:  200
				height: 100
			}
		}
		children: [child]
	}

	viewport := gg.Rect{
		x:      0
		y:      0
		width:  300
		height: 300
	}
	render_layout(mut offscreen_clipped, rgb(0, 0, 0), viewport, mut w)
	assert w.renderers.len == 0

	// Zero-area clipped container with children also emits zero renderers.
	mut zero_area := Layout{
		shape:    &Shape{
			color:      color_transparent
			clip:       true
			padding:    Padding{
				left:  20
				right: 20
			}
			shape_clip: gg.Rect{
				x:      10
				y:      10
				width:  20
				height: 50
			}
		}
		children: [child]
	}
	render_layout(mut zero_area, rgb(0, 0, 0), viewport, mut w)
	assert w.renderers.len == 0
}

fn test_distribute_scratch_skips_leaf_churn_and_reuses_capacity() {
	mut scratch := DistributeScratch{}
	mut root := Layout{
		shape:    &Shape{
			axis:       .left_to_right
			shape_type: .rectangle
			sizing:     fixed_fixed
			width:      200
			height:     50
		}
		children: [
			Layout{
				shape: &Shape{
					shape_type: .rectangle
					sizing:     fill_fixed
					height:     50
				}
			},
			Layout{
				shape: &Shape{
					shape_type: .rectangle
					sizing:     fill_fixed
					height:     50
				}
			},
		]
	}

	layout_fill_widths_with_scratch(mut root, mut scratch)
	assert f32_are_close(root.children[0].shape.width, 100)
	assert f32_are_close(root.children[1].shape.width, 100)
	cap_after_first := scratch.candidates.cap
	ptr_after_first := scratch.candidates.data

	// Reset and re-run with the same scratch: backing buffer must not reallocate.
	root.children[0].shape.width = 0
	root.children[1].shape.width = 0
	layout_fill_widths_with_scratch(mut root, mut scratch)
	assert f32_are_close(root.children[0].shape.width, 100)
	assert f32_are_close(root.children[1].shape.width, 100)
	assert scratch.candidates.cap == cap_after_first
	assert unsafe { scratch.candidates.data == ptr_after_first }
}
