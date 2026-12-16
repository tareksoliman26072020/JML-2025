{-# Language LambdaCase #-}
module CFG.Internal where

import CFG.Types
import qualified Parser.Types as AST
import Data.List (find, nub, intercalate)
import Text.Printf (printf)
import qualified Parser.Print as AST.PP

findCFGByName :: String -> [CFG] -> Maybe CFG
findCFGByName name = find ((== name) . getCFGName)

getCFGName :: CFG -> String
getCFGName = f2 . find f1 . nodes
  where
  f1 (Entry _ _ _) = True
  f1 _             = False
  
  f2 (Just (Entry _ name _)) = name
  f2 Nothing               = error "Won't happen"

getCFGType :: CFG -> AST.Type AST.Types
getCFGType cfg = 
  let finding = flip find (nodes cfg) $ \case
        Entry _ _ _ -> True
        _         -> False
  in case finding of
       Nothing -> error "won't happen"
       Just (Entry t _ _)  -> t

getCFGFormalParams :: CFG -> [AST.Expression]
getCFGFormalParams cfg = case getEntryNode cfg of
  Entry _ _ args -> args
  _              -> error "won't happen"

-----------------------------

isIfStartNode :: Node -> Bool
isIfStartNode = \case
  Node _ (BooleanExpression If _) _ -> True
  _ -> False

isIfEndNode :: Node -> Bool
isIfEndNode = \case
  Node _ (Meet If) _ -> True
  _ -> False

isForStartNode :: Node -> Bool
isForStartNode = \case
  Node _ (ForInitialization _) _ -> True
  _ -> False

isForInitNode :: Node -> Bool
isForInitNode = \case
  Node _ (ForInitialization _) _ -> True
  _ -> False

isForCondNode :: Node -> Bool
isForCondNode = \case
  Node _ (BooleanExpression For _) _ -> True
  _ -> False

isWhileCondNode :: Node -> Bool
isWhileCondNode = \case
  Node _ (BooleanExpression While _) _ -> True
  _ -> False

isForEndNode :: Node -> Bool
isForEndNode = \case
  Node _ (Meet For) _ -> True
  _ -> False

isWhileEndNode :: Node -> Bool
isWhileEndNode = \case
  Node _ (Meet While) _ -> True
  _ -> False

isBooleanExpressionNodeData :: NodeData -> Bool
isBooleanExpressionNodeData = \case
  BooleanExpression _ _ -> True
  _ -> False

isBooleanExpressionWhileNodeData :: NodeData -> Bool
isBooleanExpressionWhileNodeData = \case
  BooleanExpression While _ -> True
  _ -> False

isNodeCoorInsideIf :: CFG -> Node_Coor -> Bool
isNodeCoorInsideIf cfg nodeCoor = let
  loc = "CFG.Internal.Internal.isNodeCoorInsideIf"
  bStart = branchStart $ varFrame nodeCoor
  pos = varDeclAt nodeCoor
  logContents = [("nodeCoor",show nodeCoor),("cfg",show cfg)] in
  case lookup bStart (edges cfg) of
    Just edgess -> case edgess of
      [_] -> True
      [ifStart,elseStart]
        | pos >= elseStart -> False
        | pos >= ifStart -> True
        | otherwise -> error $ printf "%s: won't happen: %s" loc (show logContents)
    Nothing -> error $ printf "%s: edge does not exist: %s" loc (show logContents)

getEndIfNode :: CFG -> Node -> Node
getEndIfNode cfg node
  | isIfStartNode node = helper cfg node 1
  | otherwise = error $ "getEndIfNode: won't happen: " ++ show node
  where
  helper :: CFG -> Node -> Int -> Node
  helper cfg currentNode 0 = currentNode
  helper cfg currentNode counter = case findEdge_via_id cfg (getNodeId currentNode) of
    Nothing -> error "getEndIfNode: won't happen"
    Just (_,(next : _)) -> case findNode_via_id cfg next of
      nextNode
        | isIfStartNode nextNode -> helper cfg nextNode (counter + 1)
        | isIfEndNode nextNode -> helper cfg nextNode (counter - 1)
        | isForInitNode nextNode ->
            let forMeetNode = getEndForNode cfg nextNode
            in helper cfg forMeetNode counter
        | isWhileCondNode nextNode ->
            let whileMeetNode = getEndWhileNode cfg nextNode
            in helper cfg whileMeetNode counter
      nextNode -> helper cfg nextNode counter

getEndForNode :: CFG -> Node -> Node
getEndForNode cfg node = case findEdge_via_id cfg (getNodeId node) of
  Nothing -> error "getEndForNode: won't happen"
  Just (_,[next]) ->
    let forCondNode = findNode_via_id cfg next
    in case findEdge_via_id cfg (getNodeId forCondNode) of
         Nothing -> error "getEndForNode: won't happen"
         Just (_,[next1,next2]) ->
           let n = findNode_via_id cfg next2
           in if isForEndNode n then n
              else error $ "TODO: getEndForNode ==> " ++ show [next1,next2]

-- was mainly implemented to be used in JML.PrettyPrint.pp_CFG_JML
getForStep_via_parentId :: CFG -> NodeID -> Node
getForStep_via_parentId cfg parentId = let
  loc = "CFG.Internal.getForStep_via_parentId"
  logContents = [
    ("cfg",show cfg),
    ("parentId",show parentId)] in case find f (nodes cfg) of
  Nothing -> error $ constructErrorMsg loc "won't happen" logContents
  Just node -> node
  where
  f :: Node -> Bool
  f = \case
    Node _ (ForStep _) parentId2 -> parentId == parentId2
    _ -> False

getEndWhileNode :: CFG -> Node -> Node
getEndWhileNode cfg node = case findEdge_via_id cfg (getNodeId node) of
  Nothing -> error "getEndWhileNode: won't happen"
  Just (_,[_,next2]) -> findNode_via_id cfg next2

-----------------------------

findNode_via_id :: CFG -> NodeID -> Node
findNode_via_id cfg nodeId =
  case find (\n -> getNodeId n == nodeId) $ nodes cfg of
    Just node -> node
    Nothing   -> error "won't happen"

findEdge_via_id :: CFG -> NodeID -> Maybe (NodeID,[NodeID])
findEdge_via_id cfg nodeId = flip find (edges cfg) $ \(n,_) -> n==nodeId

getEdge :: CFG -> NodeID -> Maybe [NodeID]
getEdge cfg theId = lookup theId (edges cfg)

getEntryNode :: CFG -> Node
getEntryNode cfg = findNode_via_id cfg 0 

getNodeId :: Node -> NodeID
getNodeId = \case
  Entry _ _ _ -> 0
  n@End{}  -> CFG.Types.id n
  n@Node{} -> CFG.Types.id n

getPath :: NodeID -> CFG -> [Node]
getPath startId cfg =
  let currentNode = findNode_via_id cfg startId
      mNextNodeId = case findEdge_via_id cfg startId of
         -- there's no next node. This happens in an empty method with no edges
        Nothing -> Nothing
        Just (_,[]) -> error "getPath: won't happen 2"
        Just (_,[next])
          | not (isIfStartNode currentNode ||
                 isForInitNode currentNode ||
                 isWhileCondNode currentNode) -> Just next
        Just (_,(_ : _)) ->
          let endNode
               | isIfStartNode   currentNode = getEndIfNode    cfg currentNode
               | isForInitNode   currentNode = getEndForNode   cfg currentNode
               | isWhileCondNode currentNode = getEndWhileNode cfg currentNode
               | otherwise = error $ "getPath: what is this? " ++ show currentNode
          in case findEdge_via_id cfg (getNodeId endNode) of
               Just (_,[next2]) -> Just next2
               Nothing -> error "getPath: won't happen 5"
               ex -> error $ "getPath: won't happen 6: " ++ show ex
  in case currentNode of
       End{} -> [currentNode]
       _     -> currentNode : case mNextNodeId of
                  Nothing -> []
                  Just nextNodeId -> getPath nextNodeId cfg

------------------

-- gives me the kind of the scope in which the `nodeCoor` exists
findKind_via_nodeCoor :: CFG -> Node_Coor -> Maybe Kind
findKind_via_nodeCoor cfg nodeCoor = let
  loc = "CFG.Internal.findKind_via_nodeCoor"
  scopeStart = varDeclAt nodeCoor
  logContents = [
    ("cfg",show cfg),
    ("nodeCoor",show nodeCoor),
    ("scopeStart",show scopeStart)
    ]
  maybeNodeData = case [nodeData
    | Node nodeId nodeData _ <- nodes cfg
    , scopeStart == nodeId
    ] of
    [] -> Nothing
    [nodeData] -> Just nodeData
    nodeDatas -> error $ constructErrorMsg loc "won't happen1" $ logContents
      ++ [("nodeDatas",show nodeDatas)] in
  flip fmap maybeNodeData $ \case
    BooleanExpression kind _ -> kind
    _ -> error $ constructErrorMsg loc "won't happen2" $ logContents
      ++ [("maybeNodeData",show maybeNodeData)]
  

{-
  Entry wrongSum3: method type: Int, args: (Int n)
----------
  0 -> 1:
        Int res = 0.0
----------
  0 -> 2:
        For: init: Just Int i = n
----------
  2 -> 3:
        For: cond: i > 0.0
----------
  2 -> 4:
        res = res + i
----------
  2 -> 5:
        Int z = 9.0
----------
  2 -> 6:
        z = i
----------
  2 -> 7:
        If: cond: True
----------
  7 -> 8:
        v = hi
----------
  7 -> 9:
        res = res + 1.0
----------
  7 -> 10:
        v = zuzu
----------
  2 -> 11:
        Meet: If
----------
  2 -> 12:
        res = 0.0
----------
  2 -> 13:
        t = i
----------
  2 -> 14:
        For: step: i = i - 1.0
----------
  0 -> 15:
        Meet: For
----------
  End: 0 -> 16:
        return: res
========================
  (0,[1])
  (1,[2])
  (2,[3])
  (3,[4,15])
  (4,[5])
  (5,[6])
  (6,[7])
  (7,[8,11])
  (8,[9])
  (9,[10])
  (10,[11])
  (11,[12])
  (12,[13])
  (13,[14])
  (14,[3])
  (15,[16])


input:
br: BR {branchStart = 7, branchEnd = 11}

output:
[(For, BR {branchStart = 2, branchEnd = 15}), (If, BR {branchStart = 7, branchEnd = 11})]
 -}
-- getEndIfNode :: CFG -> Node -> Node
getPathToScope :: ScopeRange -> CFG -> [(Kind,ScopeRange)]
getPathToScope br cfg = helper (branchStart br) where
  helper 0 = []
  helper nodeId =
    let theNode = findNode_via_id cfg nodeId
        recordCoor
          | isIfStartNode theNode =
             let endNodeId = getEndIfNode cfg theNode
             in [(If, SR nodeId (getNodeId endNodeId))]
          | isForStartNode theNode =
             let endNodeId = getEndForNode cfg theNode
             in [(For, SR nodeId (getNodeId endNodeId))]
          | isWhileCondNode theNode =
             let endNodeId = getEndWhileNode cfg theNode
             in [(While, SR nodeId (getNodeId endNodeId))]
          | otherwise = []
    in (++ recordCoor) $ case stepBack nodeId (edges cfg) of
         Nothing -> error "getPathToScope ==> won't happen"
         Just (nextNodeId,_) -> helper nextNodeId

getPathToCoor :: Node_Coor -> CFG -> [Node_Coor]
getPathToCoor nodeCoor cfg = [scopeRange_2_nodeCoor sr
  | (_,sr) <- getPathToScope (varFrame nodeCoor) cfg
  ]
{-
data Node_Coor = Node_Coor
  { varDeclAt :: Int
  , varFrame  :: ScopeRange
  } deriving (Eq,Show)

data ScopeRange = SR
  { branchStart :: Int
  , branchEnd :: Int
  } deriving (Eq,Ord,Show)
 -}
scopeRange_2_nodeCoor :: ScopeRange -> Node_Coor
scopeRange_2_nodeCoor sr = Node_Coor {
  varDeclAt = branchStart sr,
  varFrame  = sr
}

{-
  Entry wrongSum3: method type: Int, args: (Int n)
----------
  0 -> 1:
        Int res = 0.0
----------
  0 -> 2:
        For: init: Just Int i = n
----------
  2 -> 3:
        For: cond: i > 0.0
----------
  2 -> 4:
        res = res + i
----------
  2 -> 5:
        Int z = 9.0
----------
  2 -> 6:
        z = i
----------
  2 -> 7:
        If: cond: True
----------
  7 -> 8:
        v = hi
----------
  7 -> 9:
        res = res + 1.0
----------
  7 -> 10:
        v = zuzu
----------
  2 -> 11:
        Meet: If
----------
  2 -> 12:
        res = 0.0
----------
  2 -> 13:
        t = i
----------
  2 -> 14:
        For: step: i = i - 1.0
----------
  0 -> 15:
        Meet: For
----------
  End: 0 -> 16:
        return: res
========================
  (0,[1])
  (1,[2])
  (2,[3])
  (3,[4,15])
  (4,[5])
  (5,[6])
  (6,[7])
  (7,[8,11])
  (8,[9])
  (9,[10])
  (10,[11])
  (11,[12])
  (12,[13])
  (13,[14])
  (14,[3])
  (15,[16])

input:
to = 7

output: (6,[7])
 -}
stepBack :: NodeID -> [(NodeID,[NodeID])] -> Maybe (NodeID,[NodeID])
stepBack to = find $ \(_,tos) -> to `elem` tos

-----------------------------

getVarName :: Node -> String
getVarName = \case
  Node _ (Statement stmt) _ -> AST.getVarName (AST.getStatementExpression stmt)
  node -> error $ "TODO:: getVarName ==> " ++ show node

getVarNames :: Node -> [String]
getVarNames node = let
  loc = "CFG.Internal.getVarNames" in
  case node of
    Node _ (Statement stmt) _ -> AST.getVarNames (AST.getStatementExpression stmt)
{-
Node {
  id = 11,
  nodeData = ForStep (Just (AssignStmt {varModifier = [], assign = AssignExpr {assEleft = VarExpr {varType = Nothing, varObj = [], varName = "i"}, assEright = BinOpExpr {expr1 = VarExpr {varType = Nothing, varObj = [], varName = "i"}, binOp = -, expr2 = NumberLiteral 1.0}}})
  ),
  parent = 3
}
 -}
    Node _ (ForStep mStmt) _ -> maybe [] (AST.getVarNames . AST.getStatementExpression) mStmt
    Node _ (BooleanExpression _ mExpr) _ -> maybe [] AST.getVarNames mExpr
{-
Node {
  id = 4,
  nodeData = ForInitialization (Just (AssignExpr {assEleft = VarExpr {varType = Just (BuiltInType Int), varObj = [], varName = "j"}, assEright = NumberLiteral 0.0})),
  parent = 2
}

 -}
    Node _ (ForInitialization mExpr) _ -> maybe [] AST.getVarNames mExpr
    _ -> error $ constructErrorMsg loc "TODO in getVarNames" [("node",show node)]

getVarNames2 :: [Node] -> [String]
getVarNames2 nodes = let
  loc = "CFG.Internal.getVarNames2"
  in nub $ concatMap getVarNames nodes

------------------

constructLogContents :: [(String,String)] -> String
constructLogContents contents = intercalate "\n\n  "
  $ map (\(counter,(key,value)) -> printf "%s %s"
            (yellow $ printf "%d) %s:" counter key) value)
  $ zip [1::Int ..] contents

constructLogMsg :: String -> String -> [(String,String)] -> String
constructLogMsg loc tag contents = printf
  "%s in %s\n\
  \  %s"
  (green tag) (cyan loc) (constructLogContents contents)

constructErrorMsg = constructLogMsg

yellow :: String -> String
yellow = printf "\ESC[1;33m%s\ESC[m"

cyan :: String -> String
cyan = printf "\ESC[1;36m%s\ESC[m"

green :: String -> String
green = printf "\ESC[1;32m%s\ESC[m"

------------------

{-
data NodeData = Statement AST.Statement
              | ForInitialization (Maybe AST.Expression)
              | BooleanExpression Kind (Maybe AST.Expression)
              | ForStep (Maybe AST.Statement) 
              | TryNode | CatchNode (AST.Type AST.Exception) | FinallyNode
              | Meet Kind
 -}
getExpression :: Node -> Maybe AST.Expression
getExpression = \case
  Node _ (Statement stmt) _ -> Just $ AST.getStatementExpression stmt
  Node _ (ForInitialization mExpr) _ -> mExpr
  Node _ (BooleanExpression _ mExpr) _ -> mExpr
  Node _ (ForStep mStmt) _ -> fmap AST.getStatementExpression mStmt
  node -> error $ "TODO:: getExpression ==> " ++ show node

-----------------------------

isNewlyDeclaredNode :: Node -> Bool
isNewlyDeclaredNode = \node ->
  let mExpr = getExpression node
  in case mExpr of
       Nothing -> False
       Just expr ->
         AST.isAssignExpr expr && AST.isNewVar (AST.assEleft expr)

findNewlyDeclaredNodes :: [Node] -> [Node]
findNewlyDeclaredNodes = filter isNewlyDeclaredNode

findAlreadyDeclaredNodes :: [Node] -> [Node]
findAlreadyDeclaredNodes = filter $ \node ->
  let mExpr = getExpression node
  in case mExpr of
       Nothing -> False
       Just expr ->
         AST.isAssignExpr expr && (not $ AST.isNewVar $ AST.assEleft expr)

getBranchEnd :: NodeID -> CFG -> NodeID
getBranchEnd bStart cfg = helper (nodes cfg) where
  helper = \case
    [] -> error "getBranchEnd ==> won't happen1"
    (node : rest) -> case node of
      Entry _ _ _
        | bStart == 0 ->
            let mEndId = foldr (\n acc -> case n of
                  End theId _ _ -> Just theId
                  _ -> acc) Nothing (nodes cfg)
            in case mEndId of
                 Nothing -> error "getBranchEnd ==> won't happen2"
                 Just endId -> endId
        | otherwise -> helper rest
      n@End{} -> getNodeId n
      Node{}
        | CFG.Types.id node == bStart -> case nodeData node of
            BooleanExpression If _ -> getNodeId $ getEndIfNode cfg node
            ForInitialization _ -> getNodeId $ getEndForNode cfg node
            BooleanExpression While _ -> getNodeId $ getEndWhileNode cfg node
            _ -> error $ "TODO2 ==> getBranchEnd ==> " ++ show node
        | otherwise -> helper rest

-----------------------------

{-
Node {
    id :: NodeID,
    nodeData :: NodeData,
    parent :: NodeID
  }
 -}
-- converts any node to a nodeData of `Statement`
convert :: Node -> Maybe Node
convert = \case
  Node theId nodeData parent -> case nodeData of
    ForStep mStmt -> flip fmap mStmt $ \stmt -> Node theId (Statement stmt) parent
    _ -> error $ "TODO1:: convert ==> " ++ show nodeData
  node -> error $ "TODO2:: convert ==> " ++ show node

-----------------------------

ppNode :: Node -> String
ppNode node = let
  loc = "CFG.Types.ppNode" in
  case node of
  --Entry (AST.Type AST.Types) String [AST.Expression]
    Entry methodType methodName params -> printf "%s %s (%s)"
      (AST.PP.showType methodType) methodName (intercalate ", " $ map AST.PP.showExpr params)
    Node _ nodeData _ -> ppNodeData nodeData
    End _ _ maybe_expr -> maybe "" (("return " ++) . AST.PP.showExpr) maybe_expr
    _ -> error $ printf "TODO in %s ==> %s" loc (show node)

{-
data NodeData = Statement AST.Statement
              | ForInitialization (Maybe AST.Expression)
              | BooleanExpression Kind (Maybe AST.Expression)
              | ForStep (Maybe AST.Statement) 
              | TryNode | CatchNode (AST.Type AST.Exception) | FinallyNode
              | Meet Kind
 -}
ppNodeData :: NodeData -> String
ppNodeData nodeData = let
  loc = "CFG.Types.ppNodeData"
  f mExpr = maybe "" AST.PP.showExpr mExpr in
  case nodeData of
    Statement statement -> AST.PP.showStmt statement
    BooleanExpression kind maybe_expr
      | kind `elem` [If,While] -> ppKind kind ++ "(" ++ f maybe_expr ++ ")"
      | kind == For -> f maybe_expr
    ForInitialization mExpr -> maybe "" AST.PP.showExpr mExpr
    ForStep mExpr           -> maybe "" AST.PP.showStmt mExpr
    Meet _ -> ""
    _ -> error $ printf "TODO in %s ==> %s" loc (show nodeData)

ppKind :: Kind -> String
ppKind = \case
  If -> "if"
  While -> "while"
  For -> "for"

{-
data CFG = CFG {
  nodes :: [Node],
  edges :: [(NodeID,[NodeID])]
}
 -}
ppCFG :: CFG -> String
ppCFG cfg = "CFG:\n" ++
  "  nodes:\n    " ++ intercalate "\n    " (map show $ nodes cfg) ++ "\n" ++
  "  edges:\n    " ++ intercalate "\n    " (map show $ edges cfg)
