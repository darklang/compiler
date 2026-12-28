val generateStartupStack : Platform.os -> X86_64.instr list
val generateCliArgvHelper : unit -> X86_64.instr list
val generateCliEnvironmentPackedHelper : bool -> X86_64.instr list
val generateCliGetEnvHelper : bool -> X86_64.instr list
val generateChildLaunchHelper : Platform.os -> X86_64.instr list
val generateChildCleanupHelper : Platform.os -> bool -> X86_64.instr list
val generateTerminalRuntime : Platform.os -> X86_64.instr list
val generateTerminalSignals : unit -> X86_64.instr list
