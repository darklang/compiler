-- Count lines per language while tracking strings and multiline comments.
import Data.List (intercalate)
import qualified Data.Map.Strict as M
import System.Environment
import System.FilePath (takeExtension)

data Mode = Plain | Block | Quoted Char deriving Eq
data Totals = Totals !Int !Int !Int !Int

scan :: Bool -> (Bool,Totals) -> String -> (Bool,Totals)
scan python (block,Totals files code comments blanks) = go (if block then Block else Plain) False block
  where
    go mode isCode comment [] = (mode == Block, totals)
      where totals | isCode = Totals files (code+1) comments blanks
                   | comment = Totals files code (comments+1) blanks
                   | otherwise = Totals files code comments (blanks+1)
    go Block c _ ('*':'/':xs) = go Plain c True xs
    go Block c _ (_:xs) = go Block c True xs
    go (Quoted q) c k ('\\':_:xs) = go (Quoted q) c k xs
    go (Quoted q) c k (x:xs) = go (if x==q then Plain else Quoted q) c k xs
    go Plain c _ ('#':_) | python = go Plain c True []
    go Plain c _ ('/':'/':_) | not python = go Plain c True []
    go Plain c _ ('/':'*':xs) | not python = go Block c True xs
    go Plain c k (x:xs)
      | x `elem` " \t" = go Plain c k xs
      | x `elem` "\"'" = go (Quoted x) True k xs
      | otherwise = go Plain True k xs

filesOf :: M.Map String Totals -> [String] -> M.Map String Totals
filesOf groups [] = groups
filesOf groups (path:rest) = filesOf (M.insert lang updated groups) (drop 1 remaining)
  where
    lang = case takeExtension path of
      ".rs" -> "Rust"
      ".js" -> "JavaScript"
      ".py" -> "Python"
      _ -> error path
    (body,remaining) = break (=="@@") rest
    Totals n c k b = M.findWithDefault (Totals 0 0 0 0) lang groups
    (_,updated) = foldl' (scan (lang=="Python")) (False,Totals (n+1) c k b) body

main :: IO ()
main = do
  [source] <- getArgs
  let render (lang,Totals n c k b) = intercalate "," (lang:map show [n,c,k,b])
  putStrLn (intercalate ";" (map render (M.toList (filesOf M.empty (lines (source ++ "\n"))))))
