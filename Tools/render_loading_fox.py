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

    def ease(start, end):
        u = min(1,max(0,(t-start)/(end-start)))
        return u*u*(3-2*u)

    # Compress the haunches first. The chin settles just before the tail tip.
    fold = ease(.18,1.31) - ease(2.31,2.99)
    tuck = ease(.27,1.44) - ease(2.35,2.96)
    sweep = ease(.32,1.66) - ease(2.12,2.92)
    twitch = pulse(t,.18,.13) + .58*pulse(t,1.81,.17)
    settle = pulse(t,1.48,.23)
    c.translate(128,128)
    c.scale(.88,.88)
    c.translate(-128,-128)

    def pose(a,z,weight=fold):
        return tuple(v+(w-v)*weight for v,w in zip(a,z))

    # Body and tucked forepaws.
    m(*pose((43,172),(43,157)))
    b(*pose((39,120,105,125,124,64),(48,107,74,97,96,88)))
    b(*pose((143,74,172,80,171,105),(120,97,139,112,150,129)))
    b(*pose((174,131,150,148,150,183),(160,143,161,154,158,168)))
    b(*pose((170,182,175,195,170,199),(165,171,166,178,162,183)))
    l(*pose((78,199),(70,190)))
    b(*pose((55,198,45,190,43,172),(51,188,42,170,43,157)))
    fill()
    m(*pose((132,146),(124,157)))
    b(*pose((123,164,128,178,126,185),(122,166,127,171,125,173)))
    b(*pose((139,184,144,191,144,201),(135,172,138,178,138,187)))
    l(*pose((141,201),(136,187)))
    b(*pose((140,193,131,189,111,190),(136,181,125,179,112,178)))
    b(*pose((122,182,118,163,132,146),(121,174,116,164,124,157)))
    fill(0)

    c.save()
    c.translate(151-57*tuck,72+31*tuck+3*settle-6*math.sin(math.pi*tuck))
    c.rotate(-.43*(1-tuck)+.16*math.sin(math.pi*tuck))
    size_head = .65+.35*tuck
    c.scale(size_head,size_head)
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
    eye = (1-ease(.64,1.03)+ease(2.63,2.88))
    m(109,111)
    b(121,100-3*eye,134,109-4*eye,144,122)
    b(137,121+8*eye,127,111+19*eye,109,111)
    fill(0)
    if eye>.15:
        c.arc(132,115,2.1*eye,0,math.tau)
        fill()
    c.restore()
    # Wind around the paws, then up past the nose. A black keyline
    # separates white fur from white fur as the tail crosses the body.
    def tail(left, swing, down, low, curled):
        # Cubic interpolation maintains velocity through the arcs.
        poses = (left, swing, down, low, curled)
        knots = (0, .15, .32, .61, 1)
        k = next(i for i in range(4) if sweep <= knots[i+1])
        prev, nxt = max(0,k-1), min(4,k+2)
        dt = knots[k+1]-knots[k]
        u = (sweep-knots[k])/dt
        def hermite(a,b,c,d):
            m = (c-a)*dt/(knots[k+1]-knots[prev])
            n = (d-b)*dt/(knots[nxt]-knots[k])
            return b+(c-b)*u*u*(3-2*u)+u*(1-u)*((1-u)*m-u*n)
        return tuple(map(hermite,poses[prev],poses[k],poses[k+1],poses[nxt]))

    m(*tail((82,173),(71,165),(45,153),(40,165),(42,172)))
    b(*tail((97,184,94,199,72,199),(87,184,87,206,64,211),(55,167,69,173,81,184),(47,142,72,151,98,165),(38,147,67,128,100,139)))
    b(*tail((36,201,14,181,13,144),(43,216,28,209,21,202),(93,195,100,206,102,217),(133,186,154,174,179,176),(135,149,164,167,184,133)))
    b(*tail((12,125,16,112,3,95),(12,194,5,190,-9,187),(104,226,107,234,116,241),(205,178,225,171,245,154),(201,105,187,84,166,75)))
    b(*tail((41,100,41,128,52,146),(8,183,12,164,29,159),(81,236,48,224,35,206),(231,204,195,222,167,222),(222,83,249,153,199,204)))
    l(*tail((56,153),(35,157),(31,199),(156,224),(210,234)))
    b(*tail((57,154,58,155,59,156),(37,156,39,156,41,156),(30,197,29,195,29,193),(153,225,151,225,150,225),(211,237,208,237,205,235)))
    l(*tail((64,161),(47,156),(28,187),(135,226),(180,220)))
    b(*tail((70,166,76,169,82,173),(58,156,66,161,71,165),(26,176,32,158,45,153),(86,229,36,207,40,165),(130,254,58,230,42,172)))
    c.close_path()
    c.set_line_join(cairo.LINE_JOIN_ROUND)
    c.set_line_width(7+5*fold)
    c.set_source_rgb(0,0,0)
    c.stroke_preserve()
    fill()
    return surface.get_data().tobytes()

with subprocess.Popen(['ffmpeg','-loglevel','error','-y','-f','rawvideo','-pix_fmt','bgr0',
    '-s',f'{size}x{size}','-r',str(fps),'-i','-','-an','-vcodec','libx264','-pix_fmt','yuv420p',
    '-crf','15','-movflags','+faststart',str(target)],stdin=subprocess.PIPE) as encoder:
    for i in range(frames):
        encoder.stdin.write(frame(i))
    encoder.stdin.close()
    if encoder.wait(): raise SystemExit('Encoding failed')
