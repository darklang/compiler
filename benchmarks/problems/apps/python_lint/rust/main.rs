// Check name resolution in flat Python functions and their module imports.
use std::collections::BTreeMap;

#[derive(Default)]
struct Scope {
    bindings: Vec<(usize, &'static str, String)>,
    used: BTreeMap<String, bool>,
}

impl Scope {
    fn bind(&mut self, line: usize, code: &'static str, name: &str) {
        self.bindings.push((line, code, name.to_owned()));
        self.used.insert(name.to_owned(), false);
    }

    fn report_unused(&self, diagnostics: &mut Vec<String>) {
        for (line, code, name) in &self.bindings {
            if !self.used[name] {
                diagnostics.push(format!("{line}:{code}:{name}"));
            }
        }
    }
}

fn main() {
    let source = std::env::args().nth(1).unwrap();
    let mut imports = Scope::default();
    let mut locals = Scope::default();
    let mut diagnostics = Vec::new();
    for (i, source_line) in source.lines().enumerate() {
        let line = i + 1;
        let code = source_line.split('#').next().unwrap();
        let words = code
            .split([' ', '\t', '(', ')', ',', ':', '+', '*'])
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>();
        let (target, expr) = match words.as_slice() {
            [] => continue,
            ["import", name] | ["from", _, "import", name] => {
                imports.bind(line, "F401", name);
                continue;
            }
            ["def", _, args @ ..] => {
                locals.report_unused(&mut diagnostics);
                locals = Scope::default();
                for arg in args {
                    locals.bind(line, "ARG001", arg);
                }
                continue;
            }
            ["return", expr @ ..] => (None, expr),
            [name, "=", expr @ ..] => (Some(*name), expr),
            _ => panic!("unsupported Python statement"),
        };
        for &name in expr {
            if name.parse::<i64>().is_ok() {
                continue;
            }
            if let Some(used) = locals
                .used
                .get_mut(name)
                .or_else(|| imports.used.get_mut(name))
            {
                *used = true;
            } else {
                diagnostics.push(format!("{line}:F821:{name}"));
            }
        }
        if let Some(name) = target {
            locals.bind(line, "F841", name);
        }
    }
    locals.report_unused(&mut diagnostics);
    imports.report_unused(&mut diagnostics);
    println!("{}", diagnostics.join(";"));
}
