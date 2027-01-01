# Rasterize flat SVG shapes, sampling the topmost fill at each pixel center.
app [main!] { pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.20.0/X73hGh05nNTkDHU06FHC0YfFaQB1pimX7gncRcao5mU.tar.br" }
import pf.Arg
import pf.Stdout

input = |args|
    when List.get(args, 1) is
        Ok(arg) -> Arg.display(arg)
        Err(_) -> crash("missing input")

Geometry : [Rect I64 I64, Circle I64 I64 I64]
Shape : { top : I64, bottom : I64, geometry : Geometry, color : I64 }

attribute = |word|
    when Str.split_on(word, "\"") is
        [key, value, _] ->
            when Str.split_on(key, "=") is
                [name, ""] -> (name, value)
                _ -> crash("invalid name")

        _ -> crash("invalid attribute")

tag = |line|
    when Str.split_on(line, " ") is
        [name, .. as words] -> (name, List.map(words, attribute) |> Dict.from_list)
        _ -> crash("empty element")

field = |attrs, key|
    when Dict.get(attrs, key) is
        Ok(value) -> value
        Err(_) -> crash("missing attribute")

number = |attrs, key|
    when Str.to_i64(field(attrs, key)) is
        Ok(n) -> n
        Err(_) -> crash("expected an integer")

fill = |attrs|
    when Str.to_utf8(field(attrs, "fill")) is
        [35, .. as digits] ->
            List.walk(
                digits,
                1i64,
                |acc, byte|
                    c = Num.to_i64(byte)
                    acc * 16 + (if c >= 97 then c - 87 else c - 48),
            )

        _ -> crash("invalid fill")

parse : Str -> Shape
parse = |line|
    (name, attrs) = tag(line)
    when name is
        "<rect" ->
            x = number(attrs, "x")
            y = number(attrs, "y")
            { top: y, bottom: y + number(attrs, "height"), geometry: Rect(x, x + number(attrs, "width")), color: fill(attrs) }

        "<circle" ->
            x = number(attrs, "cx")
            y = number(attrs, "cy")
            r = number(attrs, "r")
            { top: y - r, bottom: y + r, geometry: Circle(x, y, r), color: fill(attrs) }

        _ -> crash("unsupported element")

covers = |shape, x, y|
    when shape.geometry is
        Rect(left, right) -> left <= x and x < right
        Circle(cx, cy, r) ->
            dx = 2 * (x - cx) + 1
            dy = 2 * (y - cy) + 1
            dx * dx + dy * dy <= 4 * r * r

render = |width, height, shapes|
    columns = List.range({ start: At(0i64), end: Before(width) })
    rows = List.range({ start: At(0i64), end: Before(height) })
    List.walk(
        rows,
        (0i64, 0i64),
        |image, y|
            active = List.keep_if(shapes, |s| s.top <= y and y < s.bottom)
            List.walk(
                columns,
                image,
                |acc, x|
                    (count, hash) = acc
                    when List.find_first(active, |s| covers(s, x, y)) is
                        Ok(s) -> (count + 1, (hash * 131 + s.color) % 1000000007)
                        Err(_) -> (count, (hash * 131) % 1000000007),
            ),
    )

main! = |args|
    result =
        when Str.split_on(input(args), "\n") is
            [header, .. as lines] ->
                (_, attrs) = tag(header)
                when List.reverse(lines) is
                    ["</svg>", .. as elements] -> render(number(attrs, "width"), number(attrs, "height"), List.map(elements, parse))
                    _ -> crash("unclosed SVG")

            _ -> crash("missing SVG")
    (count, hash) = result
    Stdout.line!("${Num.to_str(count)} ${Num.to_str(hash)}")
