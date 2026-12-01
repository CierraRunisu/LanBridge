for s in io.lines()do assert(s~=''and s:sub(1,1)~='/'and not s:find('..',1,true)and not s:find('[%c\\]'),'压缩包包含不安全路径')end
