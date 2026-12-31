// The lecture notes shown in the pictures of the README.
//   typst compile --ignore-system-fonts waves.typ
#set document(title: "Waves", date: datetime(year: 2026, month: 11, day: 1))
#set page(paper: "a4", margin: (x: 62pt, y: 64pt), numbering: "1")
#set text(size: 11pt)
#set par(justify: true, leading: 0.75em)
#set heading(numbering: "1.1")
#show heading.where(level: 1): set text(size: 20pt)
#show heading.where(level: 2): set text(size: 14pt)
#show heading: set block(above: 1.6em, below: 1em)

#let wave(f, width: 420pt, height: 90pt, paint: rgb("#1d4ed8"), dash: none, size: 1.4pt) = {
  let n = 240
  let at(i) = (width * i / n, height / 2 - height / 2 * f(i / n))
  place(curve(
    stroke: (paint: paint, thickness: size, dash: dash),
    curve.move(at(0)),
    ..range(1, n + 1).map(i => curve.line(at(i))),
  ))
}
#let plot(caption, height: 90pt, ..waves) = figure(
  block(width: 420pt, height: height + 16pt, {
    place(dy: height / 2, line(length: 420pt, stroke: 0.6pt + gray))
    for w in waves.pos() { w }
  }),
  caption: caption,
)
#let s(x) = calc.sin(x * 1rad)
#let tau = 2 * calc.pi

= Waves

A wave carries energy from one place to another without carrying matter. When you shake
the end of a rope, the shape travels along it, while every point of the rope only moves
up and down around its resting position.

== Transverse waves

In a *transverse* wave the points move at right angles to the direction in which the wave
travels. The distance between two neighbouring crests is the *wavelength* $lambda$, and the
largest displacement is the *amplitude* $A$.

#plot([A transverse wave travelling to the right.], wave(x => s(tau * 3 * x)))

The displacement of the point at position $x$, at time $t$, is

$ y(x, t) = A sin(2 pi (x / lambda - t / T) + phi) $

where $T$ is the *period*: the time one point needs for a complete oscillation. Its inverse
$f = 1 \/ T$ is the frequency, measured in hertz.

== Speed of a wave

In one period the wave moves forward by exactly one wavelength, so its speed is

$ v = lambda / T = lambda f . $

The speed depends on the medium and not on the source. On a rope with tension $F$ and
mass per unit length $mu$ it is $v = sqrt(F \/ mu)$: a tighter rope is faster, a heavier one
is slower.

#pagebreak()
= Superposition

When two waves meet, the displacement at every point is the sum of the two. After the
meeting each wave goes on as if nothing had happened.

== Interference

Two waves with the same frequency can help or cancel each other. If their crests arrive
together the interference is *constructive*; if a crest meets a trough it is *destructive*.

#plot(
  [Two waves (thin lines) and their sum.],
  height: 120pt,
  wave(x => 0.5 * s(tau * 3 * x), height: 120pt, paint: rgb("#0f766e"), size: 0.8pt),
  wave(x => 0.5 * s(tau * 3 * x + 0.9), height: 120pt, paint: rgb("#7c3aed"), size: 0.8pt),
  wave(x => 0.5 * s(tau * 3 * x) + 0.5 * s(tau * 3 * x + 0.9), height: 120pt, paint: rgb("#dc2626")),
)

$ Delta r = n lambda quad "constructive" quad quad Delta r = (n + 1 / 2) lambda quad "destructive" $

== Standing waves

A wave that meets its own reflection on a rope of length $L$ makes a pattern that does not
travel. Some points, the *nodes*, never move. Only some wavelengths fit:

$ lambda_n = (2 L) / n , quad n = 1, 2, 3, dots $

#plot(
  [The third standing wave, at different times.],
  ..(1, 0.6, 0.2, -0.2, -0.6, -1).map(a => wave(
    x => a * s(calc.pi * 3 * x),
    paint: rgb("#1d4ed8").transparentize(if calc.abs(a) == 1 { 0% } else { 55% }),
  )),
)

#pagebreak()
= Sound

Sound is a *longitudinal* wave: the air moves back and forth along the direction of travel,
and what propagates is a change of pressure.

== The Doppler effect

A siren sounds higher while it comes closer and lower when it goes away. For a source that
moves with speed $u$ towards a listener at rest

$ f' = f v / (v - u) . $

== Beats

Two notes with close frequencies make a sound whose loudness rises and falls
$|f_1 - f_2|$ times per second. Musicians use beats to tune their instruments.

#plot([Beats.], wave(x => 0.5 * s(tau * 18 * x) + 0.5 * s(tau * 21 * x), size: 0.9pt))
