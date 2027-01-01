-- Resolve references in flat Python functions and emit diagnostics in source order.
import Data.Char (isDigit)
import Data.List (intercalate)
import qualified Data.Map.Strict as M
import System.Environment

data Binding = Binding Int String Bool
type Scope = M.Map String Binding
data State = State Scope [String] Scope [String] [String]

report :: Int -> String -> String -> String
report line code name = show line ++ ":" ++ code ++ ":" ++ name

unused :: Scope -> [String] -> [String]
unused scope order = [report line code name | name <- order, Just (Binding line code False) <- [M.lookup name scope]]

lint :: State -> (Int,String) -> State
lint state@(State imports names locals params messages) (line,text) =
  case words (map separate (takeWhile (/='#') text)) of
    [] -> state
    ["import",name] -> imported name
    ["from",_,"import",name] -> imported name
    "def":_:args -> State imports names (M.fromList [(a,bind "ARG001") | a <- args])
                         (reverse args) (unused locals params ++ messages)
    "return":expr -> foldl' resolve state expr
    name:"=":expr -> let State i ns l ps ms = foldl' resolve state expr
                     in State i ns (M.insert name (bind "F841") l) (name:ps) ms
    _ -> error text
  where
    separate c = if c `elem` "(),:+*\t" then ' ' else c
    bind code = Binding line code False
    imported name = State (M.insert name (bind "F401") imports) (name:names) locals params messages
    used (Binding l c _) = Binding l c True
    resolve s@(State i ns l ps ms) name
      | all isDigit name = s
      | M.member name l = State i ns (M.adjust used name l) ps ms
      | M.member name i = State (M.adjust used name i) ns l ps ms
      | otherwise = State i ns l ps (report line "F821" name:ms)

main :: IO ()
main = do
  [source] <- getArgs
  let State i ns l ps ms = foldl' lint (State M.empty [] M.empty [] []) (zip [1..] (lines source))
  putStrLn (intercalate ";" (reverse (unused i ns ++ unused l ps ++ ms)))
