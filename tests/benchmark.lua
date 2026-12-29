-- Reproducible hot-path microbenchmark; not an end-to-end typing latency claim.
-- nvim -u NONE -i NONE --headless -l tests/benchmark.lua
local root=vim.fn.getcwd()
vim.opt.runtimepath:prepend(root)
local csort=require("coc-sort")
local Word=require("coc-sort.word")
local uv=vim.uv or vim.loop
local temp=vim.fn.tempname()
vim.fn.mkdir(temp,"p")
csort.setup({frequency_path=temp.."/freq.json"})
local function context(query) return {get_keyword=function() return query end} end
local function get(src,q)
  local result
  src:get_completions(context(q),function(r) result=r.items end)
  return result
end
local function measure(name,reps,fn)
  for i=1,6 do fn(i) end
  collectgarbage("collect")
  local values,checksum={},0
  for i=1,reps do
    local start=uv.hrtime()
    checksum=checksum+fn(i)
    values[i]=(uv.hrtime()-start)/1e6
  end
  table.sort(values)
  print(("%s p50=%.3fms p95=%.3fms checksum=%d"):format(name,values[math.ceil(reps*.50)],values[math.ceil(reps*.95)],checksum))
end
local src=Word.new({})
local prefixes={"a","ar","arg","b","be","br","s","st","str","c","co","con","re","res","pre","app"}
measure("10k mixed prefix",120,function(i) return #get(src,prefixes[(i-1)%#prefixes+1]) end)
local big={}
for i=1,100000 do big[i]=("test%06d"):format(i) end
vim.fn.writefile(big,temp.."/large.txt")
local large=Word.new({dictionary_files={temp.."/large.txt"}})
measure("100k narrow prefix",100,function(i) return #get(large,("test%04d"):format(i%90)) end)
measure("100k repeated broad prefix",20,function() return #get(large,"test") end)
local uncached=Word.new({dictionary_files={temp.."/large.txt"},cache_size=0})
measure("100k broad uncached",12,function() return #get(uncached,"test") end)
local items={}
for i=1,3000 do
  items[i]={label="test"..i,insertText="test"..i,kind=6,source_id="lsp",detail="variable"}
end
measure("3000 simple LSP tags",50,function() return #csort.tag(context("te"),items,99) end)
local complex={}
for i=1,1500 do
  complex[i]={label="item"..i,kind=3,source_id="lsp",textEdit={newText="insert"..i,range={start={line=0,character=2},["end"]={line=0,character=4}}},additionalTextEdits={{newText="import test",range={start={line=0,character=0},["end"]={line=0,character=0}}}}}
end
measure("1500 complex LSP tags",30,function() return #csort.tag(context("it"),complex,99) end)
vim.fn.delete(temp,"rf")
