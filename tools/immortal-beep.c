// Beeps for four seconds, half a second on, half off, in step with the Caps Lock
// light (tools/immortal.sh). Small on purpose: it has to run from memory
// while the system drive is missing. Exits by itself, whatever happens.
#include <math.h>
#include <pipewire/pipewire.h>
#include <spa/param/audio/format-utils.h>
#include <unistd.h>

enum { RATE = 48000, SECONDS = 4 };
static struct pw_main_loop *loop;
static struct pw_stream *stream;
static long at;

static void process(void *data) {
  struct pw_buffer *b = pw_stream_dequeue_buffer(stream);
  if (!b) return;
  struct spa_data *d = &b->buffer->datas[0];
  float *out = d->data;
  if (!out) return;
  long n = d->maxsize / sizeof(float);
  if (b->requested && (long)b->requested < n) n = b->requested;
  for (long i = 0; i < n; i++, at++) {
    long half = RATE / 2, in = at % half, edge = in < half - in ? in : half - in;
    float loud = at < RATE * SECONDS && (at / half) % 2 == 0 ? 0.25f : 0.0f;
    if (edge < 240) loud *= edge / 240.0f; // no clicks
    out[i] = loud * sinf(2 * (float)M_PI * 880 * in / RATE);
  }
  d->chunk->offset = 0;
  d->chunk->stride = sizeof(float);
  d->chunk->size = n * sizeof(float);
  pw_stream_queue_buffer(stream, b);
  if (at > RATE * SECONDS + RATE / 4) pw_main_loop_quit(loop);
}

static const struct pw_stream_events events = {PW_VERSION_STREAM_EVENTS, .process = process};

int main(int argc, char **argv) {
  uint8_t room[1024];
  struct spa_pod_builder builder = SPA_POD_BUILDER_INIT(room, sizeof(room));
  const struct spa_pod *format[1];
  alarm(SECONDS + 4); // never linger
  pw_init(&argc, &argv);
  loop = pw_main_loop_new(NULL);
  if (!loop) return 1;
  stream = pw_stream_new_simple(pw_main_loop_get_loop(loop), "Drive unplugged",
      pw_properties_new(PW_KEY_MEDIA_TYPE, "Audio", PW_KEY_MEDIA_CATEGORY, "Playback",
                        PW_KEY_MEDIA_ROLE, "Notification", PW_KEY_NODE_LATENCY, "1024/48000", NULL),
      &events, NULL);
  if (!stream) return 1;
  format[0] = spa_format_audio_raw_build(&builder, SPA_PARAM_EnumFormat,
      &SPA_AUDIO_INFO_RAW_INIT(.format = SPA_AUDIO_FORMAT_F32, .channels = 1, .rate = RATE));
  if (pw_stream_connect(stream, PW_DIRECTION_OUTPUT, PW_ID_ANY,
          PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS, format, 1) < 0) return 1;
  pw_main_loop_run(loop);
  return 0;
}
