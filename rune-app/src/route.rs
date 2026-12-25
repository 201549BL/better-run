use rune::{Color, El, Shape, canvas_with};

use super::model::Coordinate;

/// Draws a route to fit its box. Nothing is drawn across a gap. Returns `None` if there is no line to draw.
pub(super) fn route_preview(
    segments: &[Vec<Coordinate>],
    background: Color,
    accent: Color,
) -> Option<El> {
    let valid = |point: &Coordinate| point.lat.abs() <= 90.0 && point.lon.abs() <= 180.0;
    let anchor = segments.iter().flatten().find(|point| valid(point))?;
    let long_scale = anchor.lat.to_radians().cos().abs().max(1e-6);
    let segments: Vec<Vec<[f64; 2]>> = segments
        .iter()
        .flat_map(|segment| segment.split(|point| !valid(point)))
        .filter(|segment| segment.len() >= 2)
        .map(|segment| {
            segment
                .iter()
                .map(|point| {
                    [
                        ((point.lon - anchor.lon + 180.0).rem_euclid(360.0) - 180.0) * long_scale,
                        anchor.lat - point.lat,
                    ]
                })
                .collect()
        })
        .collect();
    if segments.is_empty() {
        return None;
    }
    let ([left, top], [right, bottom]) = segments.iter().flatten().fold(
        ([f64::INFINITY; 2], [f64::NEG_INFINITY; 2]),
        |(min, max), [x, y]| {
            (
                [min[0].min(*x), min[1].min(*y)],
                [max[0].max(*x), max[1].max(*y)],
            )
        },
    );
    Some(
        canvas_with(move |[width, height], _| {
            let [width, height] = [f64::from(width), f64::from(height)];
            let scale = ((width - 24.0).max(0.0) / (right - left).max(1e-9))
                .min((height - 24.0).max(0.0) / (bottom - top).max(1e-9));
            let [cx, cy] = [(left + right) * 0.5, (top + bottom) * 0.5];
            segments.iter().fold(Shape::new(), |shape, segment| {
                let path: Vec<[f32; 2]> = segment
                    .iter()
                    .map(|[x, y]| {
                        [
                            ((x - cx) * scale + width * 0.5) as f32,
                            ((y - cy) * scale + height * 0.5) as f32,
                        ]
                    })
                    .collect();
                shape.stroke(path, 3.0, accent)
            })
        })
        .w_full()
        .h(156.0)
        .fill(background)
        .radius(10.0)
        .role("img")
        .label("Recorded route"),
    )
}
