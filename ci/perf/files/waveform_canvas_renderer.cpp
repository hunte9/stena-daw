// SPDX-FileCopyrightText: © 2026 Alexandros Theodotou <alex@zrythm.org>
// SPDX-License-Identifier: LicenseRef-ZrythmLicense

#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <tuple>
#include <utility>
#include <ranges>
#include <span>
#include <vector>

#include "frontends/gui/qquick/audio_clip_waveform_canvas_item.h"
#include "frontends/gui/qquick/waveform_canvas_item.h"
#include "frontends/gui/qquick/waveform_canvas_renderer.h"
#include "utils/units.h"

#include <au/math.hh>

namespace zrythm::frontends::gui::qquick
{

namespace
{

/** Returns the height in the waveform of an audio value in [-1, 1]. */
float
to_peak (float value)
{
  return (std::clamp (value, -1.0f, 1.0f) + 1.0f) * 0.5f;
}

/// Raw min/max of one channel over [first, last), using whole pyramid
/// blocks where possible (Stena DAW perf fix; see header).
std::pair<float, float>
range_minmax (
  const WaveformPeakPyramid *    pyramid,
  const juce::AudioSampleBuffer &buffer,
  int                            channel,
  int64_t                        first,
  int64_t                        last)
{
  const auto * samples = buffer.getReadPointer (channel);
  if (
    pyramid == nullptr || pyramid->channels != buffer.getNumChannels ()
    || pyramid->frames != buffer.getNumSamples ()
    || last - first <= WaveformPeakPyramid::block_frames)
    {
      const auto range = juce::FloatVectorOperations::findMinAndMax (
        samples + first, static_cast<int> (last - first));
      return { range.getStart (), range.getEnd () };
    }
  constexpr int64_t block = WaveformPeakPyramid::block_frames;
  const int64_t     first_block = (first + block - 1) / block;
  const int64_t     last_block = last / block; // exclusive
  float             mn = 1.0f;
  float             mx = -1.0f;
  bool              have = false;
  const auto        merge = [&] (float a, float b) {
    mn = have ? std::min (mn, a) : a;
    mx = have ? std::max (mx, b) : b;
    have = true;
  };
  if (first < first_block * block)
    {
      const auto r = juce::FloatVectorOperations::findMinAndMax (
        samples + first, static_cast<int> (first_block * block - first));
      merge (r.getStart (), r.getEnd ());
    }
  const auto &blocks = pyramid->blocks[static_cast<size_t> (channel)];
  for (int64_t b = first_block; b < last_block; ++b)
    merge (blocks[static_cast<size_t> (b)].min, blocks[static_cast<size_t> (b)].max);
  if (last_block * block < last)
    {
      const auto r = juce::FloatVectorOperations::findMinAndMax (
        samples + last_block * block,
        static_cast<int> (last - last_block * block));
      merge (r.getStart (), r.getEnd ());
    }
  return { mn, mx };
}

/** Minimum and maximum of each channel over the audio added so far. */
struct ChannelExtrema
{
  std::span<float> min_values;
  std::span<float> max_values;
  /** Whether audio was added. The entries hold audio only then. */
  bool has_audio{};
};

/**
 * @brief Adds @p count samples of @p clip from the buffer index @p
 * source_start to @p extrema.
 *
 * Samples outside the buffer are left out.
 */
void
add_buffer_peaks (
  const dsp::RenderedAudioClip &clip,
  units::sample_t               source_start,
  units::sample_t               count,
  ChannelExtrema               &extrema,
  const WaveformPeakPyramid *   pyramid = nullptr)
{
  const auto total_frames =
    units::samples (static_cast<int64_t> (clip.samples.getNumSamples ()));
  const auto first = max (units::samples (0), source_start);
  const auto last = min (total_frames, source_start + count);
  if (first >= last)
    return;
  for (const auto ch : std::views::iota (0zu, extrema.min_values.size ()))
    {
      const auto [range_min, range_max] = range_minmax (
        pyramid, clip.samples, static_cast<int> (ch),
        first.in (units::samples), last.in (units::samples));
      extrema.min_values[ch] =
        extrema.has_audio ? std::min (extrema.min_values[ch], range_min)
                          : range_min;
      extrema.max_values[ch] =
        extrema.has_audio ? std::max (extrema.max_values[ch], range_max)
                          : range_max;
    }
  extrema.has_audio = true;
}

/**
 * @brief Returns the sample of @p region that plays @p position samples
 * after the clip start.
 *
 * The loop passes of the clip start at the end of the region, and each pass
 * plays the region from its start.
 */
units::sample_t
map_to_loop_sample (const WaveformLoopRegion &region, units::sample_t position)
{
  const auto length = region.end - region.start;
  auto       phase = (position - region.end) % length;
  if (phase < units::samples (0))
    phase += length;
  return region.start + phase;
}

/**
 * @brief Adds the audio that @p clip plays in [@p from, @p to) to @p
 * extrema.
 *
 * Past the last pass of the clip, the positions play @p loop_wrap_region
 * when it is set.
 */
void
add_range_peaks (
  const dsp::RenderedAudioClip     &clip,
  units::sample_t                   from,
  units::sample_t                   to,
  std::optional<WaveformLoopRegion> loop_wrap_region,
  ChannelExtrema                   &extrema,
  const WaveformPeakPyramid *       pyramid = nullptr)
{
  auto sample_pos = from;
  while (sample_pos < to)
    {
      const auto pass = clip.pass_at (sample_pos);
      if (pass.has_value ())
        {
          const auto piece_end = min (to, pass->end);
          add_buffer_peaks (
            clip, pass->source_start + (sample_pos - pass->start),
            piece_end - sample_pos, extrema, pyramid);
          sample_pos = piece_end;
          continue;
        }
      if (!loop_wrap_region.has_value ())
        return;
      const auto &region = *loop_wrap_region;
      const auto  source = map_to_loop_sample (region, sample_pos);
      const auto  piece_end = min (to, sample_pos + (region.end - source));
      add_buffer_peaks (clip, source, piece_end - sample_pos, extrema, pyramid);
      sample_pos = piece_end;
    }
}

} // namespace

WaveformPeakPyramid
build_peak_pyramid (const juce::AudioSampleBuffer &buffer)
{
  WaveformPeakPyramid pyramid;
  pyramid.channels = buffer.getNumChannels ();
  pyramid.frames = buffer.getNumSamples ();
  if (pyramid.channels == 0 || pyramid.frames == 0)
    return pyramid;
  constexpr int64_t block = WaveformPeakPyramid::block_frames;
  const auto        num_blocks =
    static_cast<size_t> ((pyramid.frames + block - 1) / block);
  pyramid.blocks.resize (static_cast<size_t> (pyramid.channels));
  for (int ch = 0; ch < pyramid.channels; ++ch)
    {
      const auto * samples = buffer.getReadPointer (ch);
      auto        &blocks = pyramid.blocks[static_cast<size_t> (ch)];
      blocks.resize (num_blocks);
      for (size_t b = 0; b < num_blocks; ++b)
        {
          const int64_t first = static_cast<int64_t> (b) * block;
          const int64_t count = std::min (block, pyramid.frames - first);
          const auto    range = juce::FloatVectorOperations::findMinAndMax (
            samples + first, static_cast<int> (count));
          blocks[b] = { .min = range.getStart (), .max = range.getEnd () };
        }
    }
  return pyramid;
}

namespace
{

/// Process-wide pyramid cache shared by all waveform renderers, so a
/// clip recreated by arranger viewport culling while scrolling does
/// not rescan its whole buffer (Stena DAW perf fix). Keyed by buffer
/// identity + shape + generation + a sparse sample hash.
std::shared_ptr<const WaveformPeakPyramid>
shared_peak_pyramid (
  const juce::AudioSampleBuffer &buffer,
  uint64_t                       generation)
{
  uint64_t hash = 1469598103934665603ull;
  const int64_t frames = buffer.getNumSamples ();
  for (int i = 0; i < 16 && frames > 0; ++i)
    {
      const auto idx = static_cast<int> ((frames - 1) * i / 15);
      for (int ch = 0; ch < buffer.getNumChannels (); ++ch)
        {
          const float v = buffer.getSample (ch, idx);
          uint32_t    bits = 0;
          std::memcpy (&bits, &v, sizeof (bits));
          hash = (hash ^ bits) * 1099511628211ull;
        }
    }
  using Key = std::tuple<const void *, int64_t, int, uint64_t, uint64_t>;
  const Key key{
    &buffer, frames, buffer.getNumChannels (), generation, hash
  };
  static std::mutex mutex;
  static std::map<Key, std::shared_ptr<const WaveformPeakPyramid>> cache;
  std::lock_guard<std::mutex> lock (mutex);
  if (const auto it = cache.find (key); it != cache.end ())
    return it->second;
  if (cache.size () >= 64)
    cache.clear ();
  auto pyramid =
    std::make_shared<const WaveformPeakPyramid> (build_peak_pyramid (buffer));
  cache.emplace (key, pyramid);
  return pyramid;
}

} // namespace

std::vector<int64_t>
compute_frame_mapping (
  int                             canvas_width,
  double                          reference_width,
  double                          reference_x,
  std::function<int64_t (double)> content_fraction_to_frame)
{
  if (canvas_width <= 0)
    return {};

  const double eff_width =
    (reference_width > 0) ? reference_width : canvas_width;

  std::vector<int64_t> frames (static_cast<size_t> (canvas_width) + 1);
  for (const auto px : std::views::iota (0, canvas_width + 1))
    {
      const double fraction =
        (static_cast<double> (px) + reference_x) / eff_width;
      frames[static_cast<size_t> (px)] = content_fraction_to_frame (fraction);
    }
  return frames;
}

std::vector<int64_t>
compute_linear_frame_mapping (
  int     canvas_width,
  double  reference_width,
  double  reference_x,
  int64_t total_frames)
{
  return compute_frame_mapping (
    canvas_width, reference_width, reference_x, [total_frames] (double frac) {
      return static_cast<int64_t> (frac * static_cast<double> (total_frames));
    });
}

std::vector<int64_t>
compute_timeline_frame_mapping (
  int                  canvas_width,
  double               reference_width,
  double               reference_x,
  const dsp::TempoMap &tempo_map,
  dsp::TimelineTick    clip_start_tick,
  double               timeline_tick_duration)
{
  const auto clip_start_sample =
    tempo_map.tick_to_samples_rounded (clip_start_tick);

  return compute_frame_mapping (
    canvas_width, reference_width, reference_x, [&] (double fraction) {
      const auto tick = dsp::TimelineTick{ units::ticks (
        clip_start_tick.asDouble () + fraction * timeline_tick_duration) };
      const auto abs_sample = tempo_map.tick_to_samples_rounded (tick);
      return (abs_sample - clip_start_sample).in (units::samples);
    });
}

std::vector<int64_t>
compute_source_frame_mapping (
  int                         canvas_width,
  double                      reference_width,
  double                      reference_x,
  const dsp::ContentTimeWarp &warp,
  dsp::ContentTick            source_content_ticks,
  dsp::TimelineTick           source_timeline_ticks,
  int64_t                     total_frames)
{
  if (canvas_width <= 0)
    return {};
  if (
    source_content_ticks <= dsp::ContentTick{}
    || source_timeline_ticks <= dsp::TimelineTick{} || total_frames <= 0)
    return std::vector<int64_t> (static_cast<size_t> (canvas_width) + 1, 0);

  const double total_frames_d = static_cast<double> (total_frames);

  return compute_frame_mapping (
    canvas_width, reference_width, reference_x, [&] (double fraction) {
      if (fraction < 0.0)
        return int64_t{ -1 };
      const auto   rel_tl = fraction * source_timeline_ticks;
      const auto   ct = warp.timelineTicksRelativeToContent (rel_tl);
      const double frame = (ct / source_content_ticks) * total_frames_d;
      return static_cast<int64_t> (std::llround (frame));
    });
}

std::vector<std::vector<WaveformPeak>>
compute_waveform_peaks (
  const juce::AudioSampleBuffer &buffer,
  const std::vector<int64_t>    &pixel_frames,
  int                            canvas_width,
  const WaveformPeakPyramid *    pyramid)
{
  const int     num_channels = buffer.getNumChannels ();
  const int64_t total_frames = buffer.getNumSamples ();

  if (num_channels == 0 || total_frames == 0 || canvas_width <= 0)
    return {};

  if (static_cast<int> (pixel_frames.size ()) < canvas_width + 1)
    return {};

  std::vector<std::vector<WaveformPeak>> peaks (num_channels);
  for (auto &peak : peaks)
    peak.resize (canvas_width);

  for (const auto px : std::views::iota (0, canvas_width))
    {
      const int64_t start_frame = pixel_frames[static_cast<size_t> (px)];
      int64_t       end_frame = pixel_frames[static_cast<size_t> (px) + 1];

      // A pixel outside the buffer is silent.
      if (start_frame < 0 || start_frame >= total_frames)
        {
          for (auto &peak : peaks)
            peak[px] = { .min = 0.5f, .max = 0.5f };
          continue;
        }
      end_frame = std::min (end_frame, total_frames);

      const int64_t count = std::max (int64_t{ 1 }, end_frame - start_frame);

      // Safety net: verify all buffer accesses are in bounds before
      // reaching juce::AudioSampleBuffer (whose assertions only log, not
      // abort, in some configurations).
      assert (start_frame >= 0 && start_frame < total_frames);
      assert (start_frame + count <= total_frames);

      for (const auto ch : std::views::iota (0, num_channels))
        {
          const auto [range_min, range_max] = range_minmax (
            pyramid, buffer, ch, start_frame, start_frame + count);
          peaks[ch][px] = {
            .min = to_peak (range_min),
            .max = to_peak (range_max),
          };
        }
    }

  return peaks;
}

std::vector<std::vector<WaveformPeak>>
compute_rendered_clip_peaks (
  const dsp::RenderedAudioClip     &clip,
  const std::vector<int64_t>       &pixel_frames,
  int                               canvas_width,
  std::optional<WaveformLoopRegion> loop_wrap_region,
  const WaveformPeakPyramid *       pyramid)
{
  const auto &buffer = clip.samples;
  const int   num_channels = buffer.getNumChannels ();
  const auto  total_frames =
    units::samples (static_cast<int64_t> (buffer.getNumSamples ()));

  if (
    num_channels == 0 || total_frames <= units::samples (0) || canvas_width <= 0)
    return {};

  if (static_cast<int> (pixel_frames.size ()) < canvas_width + 1)
    return {};

  if (
    loop_wrap_region.has_value ()
    && loop_wrap_region->end <= loop_wrap_region->start)
    return {};

  std::vector<std::vector<WaveformPeak>> peaks (num_channels);
  for (auto &peak : peaks)
    peak.resize (canvas_width);

  std::vector<float> min_values (static_cast<size_t> (num_channels));
  std::vector<float> max_values (static_cast<size_t> (num_channels));

  for (const auto px : std::views::iota (0, canvas_width))
    {
      const auto start_frame = pixel_frames[static_cast<size_t> (px)];
      const auto end_frame =
        std::max (start_frame + 1, pixel_frames[static_cast<size_t> (px) + 1]);

      // The pixel is silent when it lies before the clip.
      if (start_frame < 0)
        {
          for (auto &peak : peaks)
            peak[px] = { .min = 0.5f, .max = 0.5f };
          continue;
        }

      std::ranges::fill (min_values, 0.f);
      std::ranges::fill (max_values, 0.f);
      ChannelExtrema extrema{
        .min_values = min_values, .max_values = max_values
      };
      add_range_peaks (
        clip, units::samples (start_frame), units::samples (end_frame),
        loop_wrap_region, extrema, pyramid);

      for (const auto ch : std::views::iota (0, num_channels))
        {
          peaks[ch][px] = {
            .min = to_peak (min_values[ch]), .max = to_peak (max_values[ch])
          };
        }
    }

  return peaks;
}

void
WaveformCanvasRenderer::synchronizeData (QCanvasPainterItem * item)
{
  auto * waveform_item = qobject_cast<WaveformCanvasItem *> (item);
  if (waveform_item == nullptr)
    return;

  const float new_width = static_cast<float> (waveform_item->width ());
  const float new_height = static_cast<float> (waveform_item->height ());

  const bool size_changed =
    !qFuzzyCompare (prev_width_, new_width)
    || !qFuzzyCompare (prev_height_, new_height);
  const uint64_t new_generation = waveform_item->bufferGeneration ();
  const bool     buffer_changed = (new_generation != prev_generation_);

  reference_width_ = waveform_item->effectiveReferenceWidth ();
  reference_x_ = waveform_item->referenceX ();
  const bool source_changed =
    !qFuzzyCompare (prev_reference_width_, reference_width_)
    || !qFuzzyCompare (prev_reference_x_, reference_x_);

  // The raw pointers below are valid only for the duration of synchronizeData()
  // (the GUI thread is blocked during this call). compute_peaks() copies the
  // data into peaks_, which paint() reads.
  waveform_color_ = waveform_item->waveformColor ();
  outline_color_ = waveform_item->outlineColor ();
  audio_buffer_ = waveform_item->audioBuffer ();
  const auto * audio_clip_item =
    qobject_cast<const AudioClipWaveformCanvasItem *> (item);
  rendered_clip_ =
    audio_clip_item != nullptr ? audio_clip_item->renderedClip ().get () : nullptr;
  const auto loop_wrap_region =
    audio_clip_item != nullptr
      ? audio_clip_item->loopPreviewRegion ()
      : std::nullopt;
  const bool loop_wrap_changed = loop_wrap_region != loop_wrap_region_;

  prev_generation_ = new_generation;
  prev_width_ = new_width;
  prev_height_ = new_height;
  canvas_width_ = new_width;
  canvas_height_ = new_height;
  prev_reference_width_ = reference_width_;
  prev_reference_x_ = reference_x_;
  loop_wrap_region_ = loop_wrap_region;

  if (buffer_changed || size_changed || source_changed || loop_wrap_changed)
    {
      // Compute per-pixel frame mapping only when peaks need recomputation.
      // Audio clips dispatch between RenderedClip timeline mapping and
      // UnwoundContent source-warp mapping; other waveform items use linear
      // mapping.
      const int canvas_width_int = static_cast<int> (new_width);
      // Stena DAW perf fix: a full-song clip canvas can be tens of
      // thousands of pixels wide; peaks/paint columns are capped and
      // stretched by paint() (px_step), which is visually identical
      // at arranger zoom levels but far cheaper to redraw on scroll.
      constexpr int kMaxWaveformColumns = 4096;
      const int     columns = std::min (canvas_width_int, kMaxWaveformColumns);
      const bool    capped =
        columns < canvas_width_int && qFuzzyIsNull (reference_x_);
      const double mapping_reference_width =
        capped ? static_cast<double> (columns) : reference_width_;
      const int mapping_width = capped ? columns : canvas_width_int;
      if (audio_clip_item != nullptr)
        {
          pixel_frames_ = audio_clip_item->computeFrameMapping (
            mapping_width, mapping_reference_width, reference_x_);
        }
      else
        {
          pixel_frames_ = compute_linear_frame_mapping (
            mapping_width, mapping_reference_width, reference_x_,
            audio_buffer_ != nullptr ? audio_buffer_->getNumSamples () : 0);
        }
      const juce::AudioSampleBuffer * pyramid_source =
        rendered_clip_ != nullptr ? &rendered_clip_->samples : audio_buffer_;
      pyramid_ =
        pyramid_source != nullptr
          ? shared_peak_pyramid (*pyramid_source, new_generation)
          : nullptr;
      compute_peaks (mapping_width);
    }
}

void
WaveformCanvasRenderer::compute_peaks (int columns)
{
  if (rendered_clip_ != nullptr)
    {
      peaks_ = compute_rendered_clip_peaks (
        *rendered_clip_, pixel_frames_, columns, loop_wrap_region_,
        pyramid_.get ());
      num_channels_ = static_cast<int> (peaks_.size ());
      return;
    }

  if (audio_buffer_ == nullptr)
    {
      peaks_.clear ();
      num_channels_ = 0;
      return;
    }

  peaks_ = compute_waveform_peaks (
    *audio_buffer_, pixel_frames_, columns, pyramid_.get ());
  num_channels_ = static_cast<int> (peaks_.size ());
}

void
WaveformCanvasRenderer::paint (QCanvasPainter * painter)
{
  if (peaks_.empty () || num_channels_ == 0)
    return;

  const float w = canvas_width_;
  const float h = canvas_height_;
  const float channel_height = h / static_cast<float> (num_channels_);
  const int   num_steps = static_cast<int> (peaks_[0].size ());
  const float px_step = w / static_cast<float> (num_steps);

  painter->setFillStyle (waveform_color_);
  painter->setStrokeStyle (outline_color_);
  painter->setLineWidth (1.0f);
  painter->setAntialias (0.0);

  for (const auto ch : std::views::iota (0, num_channels_))
    {
      painter->save ();
      painter->translate (0.0f, static_cast<float> (ch) * channel_height);

      painter->beginPath ();

      const auto &ch_peaks = peaks_.at (ch);

      // Upper envelope (max values) left-to-right
      for (const auto step : std::views::iota (0, num_steps))
        {
          const float px = static_cast<float> (step) * px_step;
          const float y = (1.0f - ch_peaks[step].max) * channel_height;
          if (step == 0)
            painter->moveTo (px, y);
          else
            painter->lineTo (px, y);
        }

      // Lower envelope (min values) right-to-left to close the shape
      for (
        const auto step : std::views::iota (0, num_steps) | std::views::reverse)
        {
          const float px = static_cast<float> (step) * px_step;
          const float y = (1.0f - ch_peaks[step].min) * channel_height;
          painter->lineTo (px, y);
        }

      painter->closePath ();
      painter->fill ();
      painter->stroke ();

      painter->restore ();
    }
}

} // namespace zrythm::frontends::gui::qquick
