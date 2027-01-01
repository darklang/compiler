"""Report undefined and unused names in a module of flat arithmetic functions."""

import sys

DELIMITERS = str.maketrans(dict.fromkeys("(),:+*\t", " "))


def lint(source):
    imports, local = {}, {}
    diagnostics = []

    def unused(scope):
        for name, (line, code, used) in scope.items():
            if not used:
                diagnostics.append(f"{line}:{code}:{name}")

    for line, text in enumerate(source.splitlines(), 1):
        words = text.partition("#")[0].translate(DELIMITERS).split()
        match words:
            case []:
                continue
            case ["import", name] | ["from", _, "import", name]:
                imports[name] = [line, "F401", False]
                continue
            case ["def", _, *args]:
                unused(local)
                local = {arg: [line, "ARG001", False] for arg in args}
                continue
            case ["return", *expr]:
                target = None
            case [target, "=", *expr]:
                pass
            case _:
                raise ValueError("unsupported Python statement")
        for name in expr:
            if name.isdecimal():
                continue
            binding = local.get(name) or imports.get(name)
            if binding:
                binding[2] = True
            else:
                diagnostics.append(f"{line}:F821:{name}")
        if target:
            local[target] = [line, "F841", False]
    unused(local)
    unused(imports)
    return ";".join(diagnostics)


if __name__ == "__main__":
    print(lint(sys.argv[1]))
