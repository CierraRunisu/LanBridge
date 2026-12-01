local M={}
function M.entries(data)
 local entries={}
 local function add(nodes,provider)
  if type(nodes)~='table' then return end
  for _,node in ipairs(nodes)do
   if type(node)=='table' then entries[#entries+1]={node=node,provider=provider} end
  end
 end
 add(data.proxies)
 if type(data['proxy-providers'])=='table' then
  for name,provider in pairs(data['proxy-providers'])do
   if type(provider)=='table' and provider.type=='inline' then add(provider.payload,name) end
  end
 end
 return entries
end
function M.count(data)
 local count=0
 for _,entry in ipairs(M.entries(data))do
  local n=entry.node
  if type(n.type)=='string' and n.type~='direct' and n.type~='reject' and
     type(n.server)=='string' and n.server~='' and tonumber(n.port) and tonumber(n.port)>0 then
   count=count+1
  end
 end
 return count
end
return M
