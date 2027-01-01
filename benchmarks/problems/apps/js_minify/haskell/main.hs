-- Tokenize flat functions and fold products before shortening local names.
import Data.Char (chr,isAlphaNum,isDigit)
import Data.List (intercalate)
import qualified Data.Map.Strict as M
import System.Environment

checksum :: String -> Int
checksum = foldl' (\h c -> (h * 131 + fromEnum c) `mod` 1000000007) 0

tokens :: String -> [String]
tokens [] = []
tokens ('/':'/':_) = []
tokens ('"':xs) = let (text,rest) = quoted xs in ('"':text) : tokens rest
  where quoted [] = error "unterminated string"
        quoted ('"':rest) = ("\"",rest)
        quoted ('\\':c:rest) = let (t,r) = quoted rest in ('\\':c:t,r)
        quoted (c:rest) = let (t,r) = quoted rest in (c:t,r)
tokens (c:xs)
  | ident c = let (text,rest) = span ident xs in (c:text) : tokens rest
  | c `elem` "=*+}" = [c] : tokens xs
  | otherwise = tokens xs
  where ident ch = isAlphaNum ch || ch=='_'

minify :: M.Map String String -> Int -> [[String]] -> String
minify _ _ [] = ""
minify env n (line:rest) = case line of
  [] -> next
  "function":name:args ->
    let params = take (length args) (map (:[]) ['a'..'z'])
    in "function " ++ name ++ "(" ++ intercalate "," params ++ "){"
       ++ minify (M.fromList (zip args params)) (length args) rest
  ["const",name,"=",a,"*",b] | all isDigit a && all isDigit b ->
    minify (M.insert name (show (read a * read b :: Int)) env) n rest
  "const":name:"=":rhs ->
    let short = [chr (97+n)]
    in "const " ++ short ++ "=" ++ expr rhs ++ ";" ++ minify (M.insert name short env) (n+1) rest
  "return":rhs -> "return " ++ expr rhs ++ next
  ["}"] -> '}' : next
  _ -> error (show line)
  where next = minify env n rest
        expr = concatMap (\word -> M.findWithDefault word word env)

main :: IO ()
main = do
  [source] <- getArgs
  let output = minify M.empty 0 (map tokens (lines source))
  putStrLn (show (length output) ++ " " ++ show (checksum output))
