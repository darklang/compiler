-- Parse JSON repository records, project query groups and serialize the result.
import Data.List (intercalate)
import System.Environment
import Text.Parsec
import Text.Parsec.String (Parser)

checksum :: String -> Int
checksum = foldl' (\h c -> (h * 131 + fromEnum c) `mod` 1000000007) 0

data Value = Object [(String,Value)] | Array [Value] | Atom String

quoted :: Parser String
quoted = between (char '"') (char '"') (many (noneOf "\""))

value :: Parser Value
value = Object <$> between (char '{') (char '}') (field `sepBy` char ',')
    <|> Array <$> between (char '[') (char ']') (value `sepBy` char ',')
    <|> Atom . show <$> quoted
    <|> Atom <$> many1 digit
  where field = (,) <$> quoted <*> (char ':' *> value)

render :: Value -> String
render (Array xs) = "[" ++ intercalate "," (map render xs) ++ "]"
render (Object xs) = "{" ++ intercalate "," [show k ++ ":" ++ render v | (k,v) <- xs] ++ "}"
render (Atom s) = s

query :: Parser [[(Bool,String)]]
query = group `sepBy1` char ',' <* eof
  where
    group = do
      keys <- many1 quoted
      piped <- option [] (between (string "|>") (string "<|") (many1 quoted))
      pure (map ((,) False) keys ++ map ((,) True) piped)

project :: Value -> (Bool,String) -> Value
project (Object fields) (False,key) = maybe (error key) id (lookup key fields)
project (Array rows) (True,key) = Array [project r (False,key) | r <- rows]
project _ _ = error "invalid query step"

main :: IO ()
main = do
  [size,q] <- getArgs
  let row i = "{\"id\":" ++ i ++ ",\"name\":\"repo-" ++ i ++ "\",\"owner\":{\"login\":\"user-" ++ i ++ "\"}}"
      rows = [row (show i) | i <- [0..read size-1 :: Int]]
      source = "{\"items\":[" ++ intercalate "," rows ++ "]}"
  doc <- either (fail . show) pure (parse (value <* eof) "document" source)
  groups <- either (fail . show) pure (parse query "query" q)
  let result = case map (foldl' project doc) groups of
        [single] -> single
        manyCols -> Array manyCols
  print (checksum (render result))
