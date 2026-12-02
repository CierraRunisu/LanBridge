-- Encode and canonically compare remote data. Old OpenWrt cjson limits numbers to 14 digits.
local j=require('cjson')
local function encode(v)
    if type(v)=='number' and v==v and math.abs(v)<math.huge then
        if v==0 then return '0' end
        if v%1==0 and math.abs(v)<=9007199254740991 then return string.format('%.0f',v) end
        return string.format('%.17g',v)
    end
    if type(v)~='table' then return j.encode(v) end
    local keys,out={},{}
    for k in pairs(v) do keys[#keys+1]=k end
    table.sort(keys)
    if type(keys[1])=='number' then
        for _,k in ipairs(keys) do out[#out+1]=encode(v[k]) end
        return '['..table.concat(out,',')..']'
    end
    for _,k in ipairs(keys) do out[#out+1]=j.encode(k)..':'..encode(v[k]) end
    return '{'..table.concat(out,',')..'}'
end
return encode
