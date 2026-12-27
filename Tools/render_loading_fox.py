"""Render the ProMax motion mark: python3 with pycairo and ffmpeg on PATH."""
import math
from pathlib import Path
import subprocess
import cairo

size, fps, frames = 512, 60, 180
target = Path(__file__).resolve().parents[1] / "Luma" / "LoadingFox.mp4"

def pulse(t, at, width):
    x = abs(t-at)/width
    return (1 + math.cos(math.pi*x))/2 if x < 1 else 0

def frame(i):
    t = i/fps
    surface = cairo.ImageSurface(cairo.FORMAT_RGB24, size, size)
    c = cairo.Context(surface)
    c.scale(size/256,size/256)
    c.set_source_rgb(0,0,0)
    c.paint()
    c.set_antialias(cairo.ANTIALIAS_BEST)
    m,l,b = c.move_to,c.line_to,c.curve_to
    def fill(v=1):
        c.close_path()
        c.set_source_rgb(v,v,v)
        c.fill()

    wake = pulse(t,1.34,1.12)
    lift = pulse(t,1.13,.77)
    twitch = pulse(t,.46,.19) - .45*pulse(t,.67,.15) + .5*pulse(t,1.94,.18)
    settle = pulse(t,2.25,.36)
    flick = pulse(t,1.53,.81)
    c.translate(128,128)
    c.scale(.88,.88)
    c.translate(-128,-128)
    # Back ear has slower follow-through than the near one.
    c.save()
    c.translate(94,103)
    c.rotate(-.16*lift+.04*settle)
    c.translate(-94,-103)
    m(112,67)
    b(127,55,147,47,164+6*twitch,43+4*twitch)
    b(163,58,158,68,149,82)
    l(127,88)
    fill()
    # Fox forehead, snout and swept cheek.
    m(34,158)
    b(32,130,39,103,55,85)
    l(58,100)
    b(62,66,87,41,118-12*twitch,24-3*twitch)
    b(126-6*twitch,33,131,48,135,62)
    b(153,70,158,85,158,106)
    b(158,116,164,125,176,132)
    b(173,146,153,149,135,142)
    b(98,132,52,103,34,158)
    fill()
    m(85,77)
    b(94,56,106,43,116-10*twitch,36-2*twitch)
    b(119-7*twitch,46,120,56,121,66)
    b(107,64,96,68,85,77)
    fill(0)
    m(177,132)
    b(168,131,159,136,172,142)
    l(182,140)
    fill(0)
    # The eye opens briefly and follows the tip of the tail.
    eye = pulse(t,1.32,.68) * (1-pulse(t,1.56,.09))
    m(109,111)
    b(121,100-3*eye,134,109-4*eye,144,122)
    b(137,121+8*eye,127,111+19*eye,109,111)
    fill(0)
    if eye>.15:
        c.arc(132,115,2.1*eye,0,math.tau)
        fill()
    c.restore()
    # Continuous circular tail, lagging the head. Keep the lower speech tip fixed.
    m(42,172)
    b(38,147,67,128,100,139)
    b(135,149,164+3*flick,167+6*flick,184+8*flick,133)
    b(201+6*flick,105,187+19*flick,84-20*flick,166+7*flick,75-37*flick)
    b(222+16*flick,83-29*flick,249,153-10*flick,199,204)
    l(210,234)
    b(211,237,208,237,205,235)
    l(180,220)
    b(130,254,58,230,42,172)
    fill()
    return surface.get_data().tobytes()

with subprocess.Popen(['ffmpeg','-loglevel','error','-y','-f','rawvideo','-pix_fmt','bgr0',
    '-s',f'{size}x{size}','-r',str(fps),'-i','-','-an','-vcodec','libx264','-pix_fmt','yuv420p',
    '-crf','15','-movflags','+faststart',str(target)],stdin=subprocess.PIPE) as encoder:
    for i in range(frames):
        encoder.stdin.write(frame(i))
    encoder.stdin.close()
    if encoder.wait(): raise SystemExit('Encoding failed')
